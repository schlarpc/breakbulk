//! Stands in for testing_macros: `#[fixture("dir/*.ext")]` globs under
//! the caller's CARGO_MANIFEST_DIR. testing_macros makes a test per file
//! and none when nothing matches; this one counts them, in `FIXTURES`,
//! and fails when there are none, so that a miss is not silent.
use proc_macro::TokenStream;

#[proc_macro_attribute]
pub fn fixture(attr: TokenStream, item: TokenStream) -> TokenStream {
    let pat = attr.to_string();
    let dir = pat.trim_matches('"').rsplit_once('/').map_or("", |(d, _)| d);
    let root = std::env::var("CARGO_MANIFEST_DIR").unwrap();
    let n = std::fs::read_dir(format!("{root}/{dir}"))
        .map(|d| d.count())
        .unwrap_or(0);
    let out = if n == 0 {
        format!("compile_error!(\"testing_macros stub: nothing matches {pat}\");")
    } else {
        format!("{item}\nconst FIXTURES: usize = {n};")
    };
    out.parse().unwrap()
}
