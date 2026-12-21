//! Stands in for wit-bindgen: `generate!` without a `path` reads `wit/`
//! under the caller's CARGO_MANIFEST_DIR.

#[macro_export]
macro_rules! generate {
    ($world:literal) => {
        pub const WIT: &str = include_str!(concat!(env!("CARGO_MANIFEST_DIR"), "/wit/w.wit"));
    };
}
