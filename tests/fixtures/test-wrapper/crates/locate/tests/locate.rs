use std::path::Path;

#[test]
fn finds_the_repository_from_current_exe() {
    let exe = std::env::current_exe().unwrap();
    println!("current_exe={}", exe.display());
    assert!(
        exe.parent().unwrap().ends_with("target/debug/deps"),
        "{}",
        exe.display()
    );
    let root = locate::root_path();
    assert_eq!(
        std::fs::read_to_string(root.join("repo-marker.txt")).unwrap(),
        "the repository root\n"
    );
    assert_eq!(
        root.join("crates/locate/Cargo.toml").canonicalize().unwrap(),
        Path::new(&std::env::var("CARGO_MANIFEST_DIR").unwrap())
            .join("Cargo.toml")
            .canonicalize()
            .unwrap()
    );
}

/// The working directory is still the package directory.
#[test]
fn runs_in_the_package_directory() {
    let cwd = std::env::current_dir().unwrap();
    println!("cwd={}", cwd.display());
    assert_eq!(
        cwd.join("Cargo.toml").canonicalize().unwrap(),
        Path::new(&std::env::var("CARGO_MANIFEST_DIR").unwrap())
            .join("Cargo.toml")
            .canonicalize()
            .unwrap()
    );
}

/// The bin is in the target directory, as wasmtime's `tests/wasi.rs`
/// assumes: its grandparent is the target directory, writable, and the
/// test binary's own. The compile-time value is the run-time one, and the
/// bin is a real file there: it finds the repository from its own path.
#[test]
fn bin_exe_is_in_the_target_directory() {
    let compiled = env!("CARGO_BIN_EXE_locate-tool");
    println!("CARGO_BIN_EXE_locate-tool={compiled}");
    assert_eq!(
        std::env::var("CARGO_BIN_EXE_locate-tool").as_deref(),
        Ok(compiled)
    );
    let bin = Path::new(compiled);
    assert!(bin.parent().unwrap().ends_with("target/debug"), "{compiled}");
    let target = bin.parent().unwrap().parent().unwrap();
    let exe = std::env::current_exe().unwrap();
    assert_eq!(
        target.canonicalize().unwrap(),
        exe.ancestors().nth(3).unwrap().canonicalize().unwrap()
    );
    std::fs::create_dir(target.join("scratch")).unwrap();
    let out = std::process::Command::new(bin).output().unwrap();
    assert!(out.status.success(), "{out:?}");
    assert_eq!(String::from_utf8(out.stdout).unwrap(), "the repository root\n");
}

#[test]
fn target_tmpdir_is_writable() {
    let d = env!("CARGO_TARGET_TMPDIR");
    std::fs::write(format!("{d}/probe"), "x").unwrap();
}
