//! Stands in for wasmtime: `component::bindgen!`'s `path` is relative to
//! the caller's CARGO_MANIFEST_DIR.

#[macro_export]
macro_rules! bindgen {
    ({ path: $p:literal }) => {
        pub const API: &str = include_str!(concat!(env!("CARGO_MANIFEST_DIR"), "/", $p));
    };
}

pub mod component {
    pub use crate::bindgen;
}
