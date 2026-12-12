fn main() {
    // A run per feature set: Cargo runs the script once for each copy of
    // `shared` whose features differ.
    let features = std::env::vars()
        .filter(|(k, _)| k.starts_with("CARGO_FEATURE_"))
        .count();
    println!("cargo:rustc-env=SHARED_SCRIPT_FEATURES={features}");
}
