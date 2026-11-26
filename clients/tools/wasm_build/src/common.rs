// SPDX-License-Identifier: AGPL-3.0-or-later
// Часть Fluxer `tools/ci/src/common.rs` (коммит 58062ed2e, clients/NOTICE.md), которая нужна
// `app_wasm.rs`: описание команды и её запуск. Код — без изменений.

use anyhow::{Context, Result, bail, ensure};
use std::ffi::{OsStr, OsString};
use std::path::PathBuf;
use std::process::{Command, Stdio};

#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) struct CommandSpec {
    pub(crate) program: OsString,
    pub(crate) args: Vec<OsString>,
    pub(crate) cwd: Option<PathBuf>,
    pub(crate) env: Vec<(OsString, OsString)>,
    pub(crate) env_remove: Vec<OsString>,
}

impl CommandSpec {
    pub(crate) fn new(program: impl Into<OsString>) -> Self {
        Self {
            program: program.into(),
            args: Vec::new(),
            cwd: None,
            env: Vec::new(),
            env_remove: Vec::new(),
        }
    }

    pub(crate) fn arg(mut self, arg: impl Into<OsString>) -> Self {
        self.args.push(arg.into());
        self
    }

    pub(crate) fn args<I, S>(mut self, args: I) -> Self
    where
        I: IntoIterator<Item = S>,
        S: Into<OsString>,
    {
        self.args.extend(args.into_iter().map(Into::into));
        self
    }

    pub(crate) fn env(mut self, key: impl Into<OsString>, value: impl Into<OsString>) -> Self {
        self.env.push((key.into(), value.into()));
        self
    }

    pub(crate) fn env_remove(mut self, key: impl Into<OsString>) -> Self {
        self.env_remove.push(key.into());
        self
    }

    pub(crate) fn current_dir(mut self, cwd: impl Into<PathBuf>) -> Self {
        self.cwd = Some(cwd.into());
        self
    }

    pub(crate) fn to_command(&self) -> Command {
        let mut command = Command::new(&self.program);
        command.args(&self.args);
        if let Some(cwd) = &self.cwd {
            command.current_dir(cwd);
        }
        for key in &self.env_remove {
            command.env_remove(key);
        }
        for (key, value) in &self.env {
            command.env(key, value);
        }
        command
    }
}

#[derive(Debug)]
pub(crate) struct CapturedOutput {
    pub(crate) status: i32,
    pub(crate) stdout: Vec<u8>,
    pub(crate) stderr: Vec<u8>,
}

pub(crate) fn run_command(spec: CommandSpec) -> Result<()> {
    println!("+ {}", display_command(&spec.program, &spec.args));
    let status = spec
        .to_command()
        .status()
        .with_context(|| format!("Failed to run {}", spec.program.to_string_lossy()))?;
    ensure!(
        status.success(),
        "Command failed with exit code {}: {}",
        status.code().unwrap_or(1),
        display_command(&spec.program, &spec.args)
    );
    Ok(())
}

pub(crate) fn output_text(spec: CommandSpec) -> Result<String> {
    let output = output(spec)?;
    String::from_utf8(output.stdout)
        .map(|value| value.trim().to_string())
        .context("Command output was not valid UTF-8")
}

fn output(spec: CommandSpec) -> Result<CapturedOutput> {
    let captured = capture(spec.clone())?;
    if captured.status == 0 {
        Ok(captured)
    } else {
        let stdout = String::from_utf8_lossy(&captured.stdout);
        let stderr = String::from_utf8_lossy(&captured.stderr);
        bail!(
            "Command failed with exit code {}: {}\n{}{}",
            captured.status,
            display_command(&spec.program, &spec.args),
            stdout,
            stderr
        );
    }
}

pub(crate) fn capture(spec: CommandSpec) -> Result<CapturedOutput> {
    println!("+ {}", display_command(&spec.program, &spec.args));
    let output = spec
        .to_command()
        .stdout(Stdio::piped())
        .stderr(Stdio::piped())
        .output()
        .with_context(|| format!("Failed to run {}", spec.program.to_string_lossy()))?;
    print!("{}", String::from_utf8_lossy(&output.stdout));
    eprint!("{}", String::from_utf8_lossy(&output.stderr));
    Ok(CapturedOutput {
        status: output.status.code().unwrap_or(1),
        stdout: output.stdout,
        stderr: output.stderr,
    })
}

pub(crate) fn command_succeeds(spec: CommandSpec) -> bool {
    spec.to_command()
        .stdout(Stdio::null())
        .stderr(Stdio::null())
        .status()
        .is_ok_and(|status| status.success())
}

pub(crate) fn display_command(program: impl AsRef<OsStr>, args: &[impl AsRef<OsStr>]) -> String {
    std::iter::once(program.as_ref().to_string_lossy().to_string())
        .chain(args.iter().map(|arg| quote_arg(arg.as_ref())))
        .collect::<Vec<_>>()
        .join(" ")
}

fn quote_arg(arg: &OsStr) -> String {
    let value = arg.to_string_lossy();
    if value.chars().all(|ch| {
        ch.is_ascii_alphanumeric() || matches!(ch, '-' | '_' | '.' | '/' | ':' | '=' | '\\')
    }) {
        value.to_string()
    } else {
        format!("{value:?}")
    }
}
