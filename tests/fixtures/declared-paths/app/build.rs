fn main() {
    println!("cargo::rerun-if-changed=build.rs");
    println!("cargo::rerun-if-changed=../shared/version.txt");
    // A path of the repository, declared absolute through the package.
    let dir = std::env::var("CARGO_MANIFEST_DIR").unwrap();
    println!("cargo::rerun-if-changed={dir}/../shared/notes.txt");
    let version = std::fs::read_to_string("../shared/version.txt")
        .map(|v| v.trim().to_owned())
        .unwrap_or_else(|_| "unknown".to_owned());
    println!("cargo::rustc-env=SHARED_VERSION={version}");
    println!("cargo::rustc-env=HOST_TOOL={}", tool::TOOL);
}
