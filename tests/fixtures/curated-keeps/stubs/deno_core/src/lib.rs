//! Stands in for deno_core: `extension!`'s files are relative to the
//! caller's CARGO_MANIFEST_DIR (and `dir`), and `ascii_str_include!` is
//! `include_str!`, relative to the file that uses it.

#[macro_export]
macro_rules! extension {
    ($name:ident, esm = [ dir $dir:literal, $file:literal ]) => {
        pub const ESM: &str =
            include_str!(concat!(env!("CARGO_MANIFEST_DIR"), "/", $dir, "/", $file));
    };
}

#[macro_export]
macro_rules! ascii_str_include {
    ($file:expr) => {
        include_str!($file)
    };
}
