//! Answering as rustc built for another host (`BREAKBULK_HOST`), so that
//! Cargo plans for the units' build machine while it runs on another
//! ("Planning on another system" in
//! docs/src/explanation/internals/planner.md).
//!
//! Cargo learns its host from `rustc -vV` alone (cargo `src/util/rustc.rs`,
//! `Rustc::new`), sent through the wrapper. Everything else it asks about
//! the host is a `--print` query without `--target` (`TargetInfo::new` for
//! `CompileKind::Host`: `kind.add_target_arg` adds none), and a host
//! compile's `--print=file-names` has none either. rustc answers those for
//! its own host, so each gets `--target <host>`.

use crate::Error;
use breakbulk_trace::rustc_args::{self, Arg};
use std::io::Write;
use std::process::{Command, ExitCode};

/// Whether `args` ask rustc's version (`-V`, `-vV`, `--version`): its
/// `host:` line, which only `-vV` prints, is the one to rewrite.
pub fn asks_version(args: &[String]) -> bool {
    rustc_args::options(args).any(|a| {
        matches!(
            a,
            Arg::Opt {
                name: "-V" | "-vV" | "-Vv" | "--version",
                ..
            }
        )
    })
}

/// `args` with `--target <host>` when they print something and name no
/// target: rustc would answer for its own host.
pub fn with_target(args: &[String], host: &str) -> Vec<String> {
    let mut v = args.to_vec();
    if !rustc_args::values(args, "--print").is_empty()
        && rustc_args::values(args, "--target").is_empty()
    {
        v.extend(["--target".to_owned(), host.to_owned()]);
    }
    v
}

/// rustc's version output with its `host:` line naming `host`.
pub fn rewrite_version(out: &str, host: &str) -> String {
    let mut s = String::with_capacity(out.len());
    for line in out.split_inclusive('\n') {
        match line.strip_prefix("host: ") {
            Some(rest) => {
                s.push_str("host: ");
                s.push_str(host);
                s.push_str(&rest[rest.trim_end_matches(['\r', '\n']).len()..]);
            }
            None => s.push_str(line),
        }
    }
    s
}

/// Runs the query `program args` as rustc built for `host` would answer it.
pub fn query(program: &[String], args: &[String], host: &str) -> Result<ExitCode, Error> {
    if !asks_version(args) {
        return crate::exec(program, &with_target(args, host));
    }
    let out = Command::new(&program[0])
        .args(&program[1..])
        .args(args)
        .output()
        .map_err(|e| Error::new(format!("{}: {e}", program[0])))?;
    let stdout = rewrite_version(&String::from_utf8_lossy(&out.stdout), host);
    std::io::stdout()
        .write_all(stdout.as_bytes())
        .and_then(|_| std::io::stderr().write_all(&out.stderr))
        .map_err(|e| Error::new(format!("writing {}'s output: {e}", program[0])))?;
    Ok(ExitCode::from(out.status.code().unwrap_or(101) as u8))
}

#[cfg(test)]
mod tests {
    use super::*;

    fn v(s: &[&str]) -> Vec<String> {
        s.iter().map(|x| x.to_string()).collect()
    }

    #[test]
    fn version_host_line() {
        let vv = "rustc 1.99.1 (abc 2026-01-01)\nbinary: rustc\nhost: x86_64-unknown-linux-gnu\nrelease: 1.99.1\n";
        assert_eq!(
            rewrite_version(vv, "aarch64-unknown-linux-gnu"),
            "rustc 1.99.1 (abc 2026-01-01)\nbinary: rustc\nhost: aarch64-unknown-linux-gnu\nrelease: 1.99.1\n"
        );
        assert_eq!(rewrite_version("host: a", "b"), "host: b");
        assert!(asks_version(&v(&["-vV"])));
        assert!(!asks_version(&v(&["-", "--print=cfg"])));
    }

    #[test]
    fn host_probes_get_a_target() {
        let host = "aarch64-unknown-linux-gnu";
        // TargetInfo::new for CompileKind::Host.
        let probe = v(&[
            "-",
            "--crate-name",
            "___",
            "--print=file-names",
            "-Wwarnings",
        ]);
        assert_eq!(
            with_target(&probe, host)[probe.len()..],
            v(&["--target", host])
        );
        assert_eq!(
            with_target(&v(&["--print", "sysroot"]), host),
            v(&["--print", "sysroot", "--target", host])
        );
        // A target probe, and a query that prints nothing, stay as they are.
        let target = v(&["-", "--print=cfg", "--target", "wasm32-wasip2"]);
        assert_eq!(with_target(&target, host), target);
        assert_eq!(
            with_target(&v(&["--target=x", "--print=cfg"]), host).len(),
            2
        );
        assert_eq!(with_target(&v(&["-vV"]), host), v(&["-vV"]));
    }
}
