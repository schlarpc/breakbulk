fn main() {
    // A run whose script `-p base` compiles as the selected package's, and
    // `-p a` as a dependency's, with one `-C metadata`.
    let out = std::env::var("OUT_DIR").unwrap();
    std::fs::write(format!("{out}/name.rs"), "\"base\"").unwrap();
}
