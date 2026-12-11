use std::{env, path::PathBuf};

fn main() {
    let out = PathBuf::from(env::var("OUT_DIR").unwrap());
    // The bindings' layout assertions fail to compile when bindgen makes
    // `pair` opaque.
    bindgen::Builder::default()
        .header("csrc/pair.h")
        .allowlist_type("pair")
        .generate()
        .expect("bindgen")
        .write_to_file(out.join("bindings.rs"))
        .unwrap();
    println!("cargo:rerun-if-changed=csrc/pair.h");
}
