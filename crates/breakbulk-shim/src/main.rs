//! breakbulk-shim: the rustc wrapper, rustdoc wrapper and build-script stub
//! that let `breakbulk-plan` trace Cargo without compiling anything.
//!
//! Modes (see "`breakbulk-shim` modes" in
//! docs/src/explanation/internals/planner.md):
//!
//! | Mode | Detected by | Action |
//! | --- | --- | --- |
//! | Build-script stub | `breakbulk-stub.json` beside the running executable | record env, print sentinels |
//! | Test runner | the executable's file name is `breakbulk-test-runner` | exit 0 |
//! | Rustdoc | the executable's file name contains `rustdoc` | queries go to the real rustdoc; otherwise record, exit 0 |
//! | Query | `-vV`, `-V`, `--version`, any `--print`, or `-` as input | record (env = Cargo's own env), then `exec` the real rustc |
//! | Compile | `--crate-name` and an input file | record, fake outputs |
//!
//! As `RUSTC_WRAPPER` the shim is started as `shim [workspace-wrapper] rustc ARGS…`.
//! A variant's own rustc wrapper cannot also be Cargo's `RUSTC_WRAPPER`, so
//! the planner passes it in `BREAKBULK_RUSTC_WRAPPER` and the shim puts it
//! first in the chain, where Cargo would have.
//! As `RUSTDOC` it must be started through a path whose file name contains
//! `rustdoc` (the planner makes a `rustdoc` symlink to the shim), and finds the
//! real rustdoc in `$BREAKBULK_RUSTDOC`.
//! As the runner of a traced `cargo test` it is started through a
//! `breakbulk-test-runner` symlink, with a faked test binary to run.
//!
//! Environment:
//! - `BREAKBULK_RECORD`: directory for records (required for compile, rustdoc and stubs).
//! - `BREAKBULK_RUSTDOC`: the real rustdoc (rustdoc mode).
//! - `BREAKBULK_METADATA`: `cargo metadata` JSON for stubs (default `$BREAKBULK_RECORD/metadata.json`).
//! - `BREAKBULK_HOST`: the host triple to answer as ([`host`]), when the
//!   units' build machine is not the planning machine.
//! - `BREAKBULK_STORE_PATHS`: `PLANNING=UNIT` store path pairs; a program
//!   of the chain named by the units' path runs as the planning one.

mod compile;
mod host;
mod stub;

use breakbulk_trace::names::{
    HOST_ENV, RECORD_ENV, RUSTC_WRAPPER_ENV, RUSTDOC_ENV, STORE_PATHS_ENV, TEST_RUNNER,
};
use breakbulk_trace::record::{Mode, Record};
use breakbulk_trace::rustc_args::RustcArgs;
use std::ffi::OsString;
use std::path::{Path, PathBuf};
use std::process::{Command, ExitCode};

#[derive(Debug)]
pub struct Error(String);

impl Error {
    pub fn new(msg: impl Into<String>) -> Error {
        Error(msg.into())
    }
    pub fn io(path: &Path, e: std::io::Error) -> Error {
        Error(format!("{}: {e}", path.display()))
    }
}

fn record_dir() -> Result<PathBuf, Error> {
    std::env::var_os(RECORD_ENV)
        .filter(|v| !v.is_empty())
        .map(PathBuf::from)
        .ok_or_else(|| Error::new(format!("{RECORD_ENV} is not set")))
}

/// Replaces this process with `program args` (or runs it and forwards its
/// exit status where `exec` is unavailable).
fn exec(program: &[String], args: &[String]) -> Result<ExitCode, Error> {
    let mut cmd = Command::new(&program[0]);
    cmd.args(&program[1..]).args(args);
    #[cfg(unix)]
    {
        use std::os::unix::process::CommandExt;
        let e = cmd.exec();
        Err(Error::new(format!("exec {}: {e}", program[0])))
    }
    #[cfg(not(unix))]
    {
        let status = cmd
            .status()
            .map_err(|e| Error::new(format!("{}: {e}", program[0])))?;
        Ok(ExitCode::from(status.code().unwrap_or(1) as u8))
    }
}

/// Splits `[wrapper…, rustc, args…]`: the program chain is every leading
/// argument that is not an option. Cargo always starts rustc's arguments with
/// an option (`--crate-name`, `-vV`, `-`, `--print…`).
fn split_chain(argv: &[String]) -> (Vec<String>, Vec<String>) {
    let n = argv.iter().take_while(|a| !a.starts_with('-')).count();
    (argv[..n].to_vec(), argv[n..].to_vec())
}

fn is_test_runner(argv0: &OsString) -> bool {
    Path::new(argv0).file_name() == Some(TEST_RUNNER.as_ref())
}

fn is_rustdoc_invocation(argv0: &OsString) -> bool {
    Path::new(argv0)
        .file_name()
        .is_some_and(|f| f.to_string_lossy().contains("rustdoc"))
}

fn rustdoc_mode(args: Vec<String>) -> Result<ExitCode, Error> {
    let real =
        std::env::var(RUSTDOC_ENV).map_err(|_| Error::new(format!("{RUSTDOC_ENV} is not set")))?;
    let query = args.iter().any(|a| {
        matches!(a.as_str(), "-vV" | "-Vv" | "-V" | "--version") || a.starts_with("--print")
    });
    if query {
        return exec(&[real], &args);
    }
    let dir = record_dir()?;
    let a = RustcArgs::parse(&args);
    let label = a.crate_name.clone().unwrap_or_else(|| "rustdoc".into());
    Record::of_process(Mode::Rustdoc, &[real], &args)
        .write(&dir, &label)
        .map_err(|e| Error::new(format!("writing record: {e}")))?;
    Ok(ExitCode::SUCCESS)
}

fn wrapper_mode(argv: Vec<String>) -> Result<ExitCode, Error> {
    let (mut program, args) = split_chain(&argv);
    if program.is_empty() {
        return Err(Error::new(
            "expected to be started as RUSTC_WRAPPER (`breakbulk-shim rustc ARGS`), as RUSTDOC, or as a build-script stub",
        ));
    }
    if let Some(w) = std::env::var_os(RUSTC_WRAPPER_ENV).filter(|w| !w.is_empty()) {
        program.insert(0, w.to_string_lossy().into_owned());
    }
    if let Ok(v) = std::env::var(STORE_PATHS_ENV) {
        let pairs = breakbulk_trace::store_paths::decode(&v);
        for p in &mut program {
            *p = breakbulk_trace::store_paths::to_planning(p, &pairs);
        }
    }
    let host = std::env::var(HOST_ENV).ok().filter(|h| !h.is_empty());
    let a = RustcArgs::parse(&args);
    if a.is_query || a.crate_name.is_none() || a.input.is_none() {
        // Queries are recorded too: their env is Cargo's own process env
        // (Cargo adds nothing to it), which is the baseline the planner
        // subtracts. It includes variables Cargo sets on itself at startup,
        // such as SSL_CERT_FILE from openssl-probe.
        if let Ok(dir) = record_dir() {
            Record::of_process(Mode::Query, &program, &args)
                .write(&dir, "rustc")
                .map_err(|e| Error::new(format!("writing record: {e}")))?;
        }
        return match &host {
            Some(h) => host::query(&program, &args, h),
            None => exec(&program, &args),
        };
    }
    compile::run(&record_dir()?, &program, &args, &a, host.as_deref())?;
    Ok(ExitCode::SUCCESS)
}

fn real_main() -> Result<ExitCode, Error> {
    if let Some(marker) = stub::detect() {
        let dir = record_dir().map_err(|e| Error::new(format!("build-script stub: {}", e.0)))?;
        stub::run(&dir, &marker)?;
        return Ok(ExitCode::SUCCESS);
    }
    let mut it = std::env::args_os();
    let argv0 = it.next().unwrap_or_default();
    // The test binaries are empty files: running them would fail.
    if is_test_runner(&argv0) {
        return Ok(ExitCode::SUCCESS);
    }
    let rest: Vec<String> = it.map(|a| a.to_string_lossy().into_owned()).collect();
    if is_rustdoc_invocation(&argv0) {
        return rustdoc_mode(rest);
    }
    wrapper_mode(rest)
}

fn main() -> ExitCode {
    match real_main() {
        Ok(c) => c,
        Err(Error(msg)) => {
            eprintln!("breakbulk-shim: {msg}");
            ExitCode::from(101)
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn chain() {
        let v = |s: &[&str]| s.iter().map(|x| x.to_string()).collect::<Vec<_>>();
        let (p, a) = split_chain(&v(&[
            "/bin/clippy-driver",
            "/bin/rustc",
            "--crate-name",
            "x",
        ]));
        assert_eq!(p, ["/bin/clippy-driver", "/bin/rustc"]);
        assert_eq!(a, ["--crate-name", "x"]);
        let (p, a) = split_chain(&v(&["/bin/rustc", "-vV"]));
        assert_eq!((p.len(), a.len()), (1, 1));
    }
}
