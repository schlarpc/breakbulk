fn main() {
    // A run per feature set, whose output the library reads.
    let n = std::env::vars()
        .filter(|(k, _)| k.starts_with("CARGO_FEATURE_"))
        .count();
    let out = std::env::var("OUT_DIR").unwrap();
    std::fs::write(format!("{out}/count.rs"), format!("pub const COUNT: usize = {n};")).unwrap();
}
