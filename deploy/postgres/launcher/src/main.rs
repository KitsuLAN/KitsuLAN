// SPDX-License-Identifier: AGPL-3.0-or-later
//! Запуск Postgres в образе без оболочки (Р310, `deploy/postgres`).
//!
//! `initdb` без `/bin/sh` не работает (служебные процессы он поднимает через `popen`), поэтому пустой кластер
//! собирается при сборке образа. Если в `PGDATA` кластера нет, запускатель копирует заготовку рядом с ним,
//! в однопользовательском режиме создаёт пользователя `POSTGRES_USER` (пароль — `POSTGRES_PASSWORD`) и его
//! базу `POSTGRES_DB`, затем переименовывает копию в `PGDATA`: прерванный первый запуск не оставит
//! полкластера.
//!
//! Пользователь — не суперпользователь (Р311): владелец своей базы и может создавать базы (проверке
//! восстановления бэкапа нужна своя). Расширения (`vector`, `pg_search`) уже лежат в `template1` заготовки —
//! их создаёт только суперпользователь, а новая база получает их копированием. Исключение —
//! `POSTGRES_USER=postgres`: это первая роль кластера, суперправа с неё не снять. Дальше — `exec postgres -D PGDATA <аргументы>`: первым процессом
//! контейнера остаётся сам Postgres, сигналы остановки приходят ему.
//!
//! Рабочая роль ядра (Р314) — `<POSTGRES_USER>_app` с паролем `POSTGRES_APP_PASSWORD`: создаётся при первом
//! запуске и приводится в порядок на каждом следующем (есть — новый пароль, нет — создаётся), тоже в
//! однопользовательском режиме до `exec`. Так её получает и кластер, созданный раньше, а пароль меняется
//! перезапуском. Права ей выдаёт миграция ядра (`grant_app_role()`). Не вышло (старый том, где первая роль
//! — не `postgres`) — предупреждение, Postgres всё равно запускается.

use std::io::{Read, Write};
use std::os::unix::fs::PermissionsExt;
use std::os::unix::process::CommandExt;
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};
use std::{env, fs, io};

const TEMPLATE: &str = "/usr/share/kitsulan-postgres/template";
const DEFAULT_PGDATA: &str = "/var/lib/postgresql/18/docker";

fn main() {
    let data = PathBuf::from(env::var("PGDATA").unwrap_or_else(|_| DEFAULT_PGDATA.into()));
    if !data.join("PG_VERSION").exists() {
        if let Err(error) = first_start(&data) {
            eprintln!("kitsulan-postgres: первый запуск: {error}");
            std::process::exit(1);
        }
    } else {
        restrict(&data);
        ensure_app_role(&data);
    }
    let error = Command::new("postgres")
        .arg("-D")
        .arg(&data)
        .args(env::args_os().skip(1))
        .exec();
    eprintln!("kitsulan-postgres: postgres: {error}");
    std::process::exit(1);
}

/// Права каталога кластера — 0700 на каждом старте, как у официального образа: Kubernetes с `fsGroup`
/// открывает том группе (Р344), и с правами g+rwx Postgres не запускается. Не вышло — предупреждение.
fn restrict(data: &Path) {
    if let Err(error) = fs::set_permissions(data, fs::Permissions::from_mode(0o700)) {
        eprintln!("kitsulan-postgres: права {}: {error}", data.display());
    }
}

/// Кто и что создаётся при первом запуске.
#[derive(Debug, PartialEq)]
struct Setup {
    user: String,
    password: String,
    database: String,
    /// Пароль рабочей роли ядра (Р314); нет — рабочей роли нет, всё одной ролью.
    app_password: Option<String>,
}

/// Тег тела `DO`: пароль с ним не допускается, иначе он закончил бы тело раньше времени.
const BODY_TAG: &str = "$kitsulan_app$";

impl Setup {
    fn from_env(get: impl Fn(&str) -> Option<String>) -> Result<Self, String> {
        let user = get("POSTGRES_USER")
            .filter(|u| !u.is_empty())
            .unwrap_or_else(|| "postgres".into());
        let password = get("POSTGRES_PASSWORD")
            .filter(|p| !p.is_empty())
            .ok_or("POSTGRES_PASSWORD не задан — без пароля кластер не создаётся")?;
        let database = get("POSTGRES_DB")
            .filter(|d| !d.is_empty())
            .unwrap_or_else(|| user.clone());
        let app_password = get("POSTGRES_APP_PASSWORD").filter(|p| !p.is_empty());
        let app = app_password.clone().unwrap_or_default();
        for (name, value) in [
            ("POSTGRES_USER", &user),
            ("POSTGRES_PASSWORD", &password),
            ("POSTGRES_DB", &database),
            ("POSTGRES_APP_PASSWORD", &app),
        ] {
            // Однопользовательский режим читает по команде на строку.
            if value.contains(['\n', '\r', '\0']) {
                return Err(format!(
                    "{name}: перевод строки и нулевой байт не допускаются"
                ));
            }
        }
        if app.contains(BODY_TAG) {
            return Err(format!("POSTGRES_APP_PASSWORD: «{BODY_TAG}» не допускается"));
        }
        Ok(Setup {
            user,
            password,
            database,
            app_password,
        })
    }

    /// Рабочая роль: есть — вход и новый пароль, без лишних прав; нет — создаётся. Одной строкой.
    fn app_sql(&self) -> Option<String> {
        let password = literal(self.app_password.as_deref()?);
        let name = format!("{}_app", self.user);
        let role = identifier(&name);
        let tag = BODY_TAG;
        Some(format!(
            "DO {tag} BEGIN IF EXISTS (SELECT FROM pg_roles WHERE rolname = {}) THEN \
             ALTER ROLE {role} LOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE PASSWORD {password}; \
             ELSE CREATE ROLE {role} LOGIN PASSWORD {password}; END IF; END {tag}\n",
            literal(&name)
        ))
    }

    /// Команды однопользовательского режима: по одной на строку.
    fn sql(&self) -> String {
        let user = identifier(&self.user);
        let password = literal(&self.password);
        let mut sql = if self.user == "postgres" {
            format!("ALTER ROLE postgres PASSWORD {password}\n")
        } else {
            format!("CREATE ROLE {user} LOGIN CREATEDB PASSWORD {password}\n")
        };
        if self.database != "postgres" {
            sql.push_str(&format!(
                "CREATE DATABASE {} OWNER {user}\n",
                identifier(&self.database)
            ));
        }
        if let Some(app) = self.app_sql() {
            sql.push_str(&app);
        }
        sql
    }
}

fn identifier(name: &str) -> String {
    format!("\"{}\"", name.replace('"', "\"\""))
}

fn literal(value: &str) -> String {
    format!("'{}'", value.replace('\'', "''"))
}

fn first_start(data: &Path) -> Result<(), String> {
    let setup = Setup::from_env(|name| env::var(name).ok())?;
    let staging = data.with_extension("init");
    // На новом томе есть только /var/lib/postgresql: каталог версии создаётся здесь.
    if let Some(parent) = data.parent() {
        fs::create_dir_all(parent).map_err(|e| format!("{}: {e}", parent.display()))?;
    }
    if staging.exists() {
        fs::remove_dir_all(&staging).map_err(|e| format!("{}: {e}", staging.display()))?;
    }
    copy_tree(Path::new(TEMPLATE), &staging).map_err(|e| format!("копия заготовки: {e}"))?;
    fs::set_permissions(&staging, fs::Permissions::from_mode(0o700)).map_err(|e| e.to_string())?;
    single_user(&staging, &setup.sql())?;
    fs::rename(&staging, data)
        .map_err(|e| format!("{} → {}: {e}", staging.display(), data.display()))?;
    eprintln!(
        "kitsulan-postgres: кластер создан: пользователь {}, база {}",
        setup.user, setup.database
    );
    Ok(())
}

/// Кластер уже есть: рабочая роль — в порядок. Не вышло — предупреждение: Postgres запускается всё равно,
/// ядро без роли не войдёт и скажет об этом само.
fn ensure_app_role(data: &Path) {
    let sql = match Setup::from_env(|name| env::var(name).ok()) {
        Ok(setup) => setup.app_sql(),
        Err(error) => {
            eprintln!("kitsulan-postgres: рабочая роль не проверена: {error}");
            None
        }
    };
    if let Some(sql) = sql
        && let Err(error) = single_user(data, &sql)
    {
        eprintln!("kitsulan-postgres: рабочая роль не приведена в порядок: {error}");
    }
}

/// `postgres --single`: команды — на вход; ошибка — по коду выхода или строке `ERROR:`/`FATAL:` в выводе.
fn single_user(data: &Path, sql: &str) -> Result<(), String> {
    let mut child = Command::new("postgres")
        .args(["--single", "-D"])
        .arg(data)
        .arg("postgres")
        .stdin(Stdio::piped())
        .stdout(Stdio::null())
        .stderr(Stdio::piped())
        .spawn()
        .map_err(|e| format!("postgres --single: {e}"))?;
    child
        .stdin
        .take()
        .expect("stdin")
        .write_all(sql.as_bytes())
        .map_err(|e| e.to_string())?;
    let mut log = String::new();
    child
        .stderr
        .take()
        .expect("stderr")
        .read_to_string(&mut log)
        .map_err(|e| e.to_string())?;
    let status = child.wait().map_err(|e| e.to_string())?;
    if !status.success() || log.contains("ERROR:") || log.contains("FATAL:") {
        return Err(format!("postgres --single ({status}):\n{log}"));
    }
    Ok(())
}

/// Копия дерева с правами файлов и каталогов; в пустом кластере ссылок нет.
fn copy_tree(from: &Path, to: &Path) -> io::Result<()> {
    fs::create_dir(to)?;
    for entry in fs::read_dir(from)? {
        let entry = entry?;
        let target = to.join(entry.file_name());
        if entry.file_type()?.is_dir() {
            copy_tree(&entry.path(), &target)?;
        } else {
            fs::copy(entry.path(), &target)?;
        }
    }
    fs::set_permissions(to, fs::metadata(from)?.permissions())
}

#[cfg(test)]
mod tests {
    use super::*;

    fn env_of(pairs: &[(&str, &str)]) -> impl Fn(&str) -> Option<String> {
        let pairs: Vec<(String, String)> = pairs
            .iter()
            .map(|(k, v)| (k.to_string(), v.to_string()))
            .collect();
        move |name| {
            pairs
                .iter()
                .find(|(k, _)| k == name)
                .map(|(_, v)| v.clone())
        }
    }

    #[test]
    fn user_and_database_with_quotes_are_escaped() {
        let setup = Setup::from_env(env_of(&[
            ("POSTGRES_USER", "kit\"su"),
            ("POSTGRES_PASSWORD", "it's"),
            ("POSTGRES_DB", "db"),
        ]))
        .unwrap();
        assert_eq!(
            setup.sql(),
            "CREATE ROLE \"kit\"\"su\" LOGIN CREATEDB PASSWORD 'it''s'\nCREATE DATABASE \"db\" OWNER \"kit\"\"su\"\n"
        );
    }

    #[test]
    fn defaults_follow_the_official_image() {
        let setup = Setup::from_env(env_of(&[("POSTGRES_PASSWORD", "p")])).unwrap();
        assert_eq!(
            (setup.user.as_str(), setup.database.as_str()),
            ("postgres", "postgres")
        );
        assert_eq!(setup.sql(), "ALTER ROLE postgres PASSWORD 'p'\n");
        let setup = Setup::from_env(env_of(&[
            ("POSTGRES_USER", "kitsulan"),
            ("POSTGRES_PASSWORD", "p"),
        ]))
        .unwrap();
        assert_eq!(setup.database, "kitsulan");
    }

    #[test]
    fn the_working_role_is_created_or_brought_in_line() {
        let setup = Setup::from_env(env_of(&[
            ("POSTGRES_USER", "kitsulan"),
            ("POSTGRES_PASSWORD", "p"),
            ("POSTGRES_APP_PASSWORD", "it's"),
        ]))
        .unwrap();
        let app = setup.app_sql().unwrap();
        assert!(app.starts_with("DO $kitsulan_app$ BEGIN IF EXISTS (SELECT FROM pg_roles WHERE rolname = 'kitsulan_app')"));
        assert!(app.contains("ALTER ROLE \"kitsulan_app\" LOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE PASSWORD 'it''s';"));
        assert!(app.contains("ELSE CREATE ROLE \"kitsulan_app\" LOGIN PASSWORD 'it''s';"));
        assert_eq!(app.matches('\n').count(), 1, "одна строка — одна команда");
        assert!(setup.sql().ends_with(&app));

        let alone = Setup::from_env(env_of(&[("POSTGRES_USER", "kitsulan"), ("POSTGRES_PASSWORD", "p")])).unwrap();
        assert_eq!(alone.app_sql(), None);

        assert!(Setup::from_env(env_of(&[
            ("POSTGRES_PASSWORD", "p"),
            ("POSTGRES_APP_PASSWORD", "x$kitsulan_app$y"),
        ]))
        .is_err());
    }

    #[test]
    fn the_cluster_directory_is_closed_to_the_group() {
        let dir = std::env::temp_dir().join(format!("kitsulan-postgres-test-{}", std::process::id()));
        fs::create_dir_all(&dir).unwrap();
        fs::set_permissions(&dir, fs::Permissions::from_mode(0o2770)).unwrap();
        restrict(&dir);
        let mode = fs::metadata(&dir).unwrap().permissions().mode() & 0o7777;
        fs::remove_dir(&dir).unwrap();
        assert_eq!(mode, 0o700);
    }

    #[test]
    fn no_password_or_a_newline_is_refused() {
        assert!(Setup::from_env(env_of(&[("POSTGRES_USER", "kitsulan")])).is_err());
        assert!(Setup::from_env(env_of(&[("POSTGRES_PASSWORD", "a\nb")])).is_err());
    }
}
