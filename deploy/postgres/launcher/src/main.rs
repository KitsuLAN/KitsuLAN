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
    if !data.join("PG_VERSION").exists()
        && let Err(error) = first_start(&data)
    {
        eprintln!("kitsulan-postgres: первый запуск: {error}");
        std::process::exit(1);
    }
    let error = Command::new("postgres")
        .arg("-D")
        .arg(&data)
        .args(env::args_os().skip(1))
        .exec();
    eprintln!("kitsulan-postgres: postgres: {error}");
    std::process::exit(1);
}

/// Кто и что создаётся при первом запуске.
#[derive(Debug, PartialEq)]
struct Setup {
    user: String,
    password: String,
    database: String,
}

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
        for (name, value) in [
            ("POSTGRES_USER", &user),
            ("POSTGRES_PASSWORD", &password),
            ("POSTGRES_DB", &database),
        ] {
            // Однопользовательский режим читает по команде на строку.
            if value.contains(['\n', '\r', '\0']) {
                return Err(format!(
                    "{name}: перевод строки и нулевой байт не допускаются"
                ));
            }
        }
        Ok(Setup {
            user,
            password,
            database,
        })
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
    fn no_password_or_a_newline_is_refused() {
        assert!(Setup::from_env(env_of(&[("POSTGRES_USER", "kitsulan")])).is_err());
        assert!(Setup::from_env(env_of(&[("POSTGRES_PASSWORD", "a\nb")])).is_err());
    }
}
