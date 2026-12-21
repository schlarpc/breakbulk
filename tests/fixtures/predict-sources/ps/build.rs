fn main() {
    println!("cargo:rerun-if-changed=proto/x.proto");
    let proto = std::fs::read_to_string("proto/x.proto").unwrap();
    println!("cargo:rustc-env=PROTO={}", proto.trim());
    // Generated code the library includes through a variable, not
    // through OUT_DIR itself: prediction takes it to be generated.
    let out = std::env::var("OUT_DIR").unwrap();
    std::fs::write(format!("{out}/gen.rs"), "pub const GEN: u32 = 0;\n").unwrap();
    println!("cargo:rustc-env=GEN_DIR={out}");
}
