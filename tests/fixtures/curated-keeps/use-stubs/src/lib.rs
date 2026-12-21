wit_bindgen::generate!("w");
wasmtime::component::bindgen!({ path: "api/a.wit" });
wiggle::from_witx!({ witx: ["witx/a.witx"] });
deno_core::extension!(ext, esm = [ dir "js", "a.js" ]);
pub const B: &str = deno_core::ascii_str_include!("b.js");

pub fn all() -> String {
    [WIT, API, WITX, ESM, B].map(str::trim).join(" ")
}

#[cfg(test)]
mod tests {
    #[test]
    fn all() {
        assert_eq!(super::all(), "w a witx esm b");
    }

    #[testing_macros::fixture("fixtures/*.txt")]
    #[test]
    fn fixtures() {
        assert_eq!(FIXTURES, 2);
    }
}
