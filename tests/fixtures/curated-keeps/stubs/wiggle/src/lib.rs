//! Stands in for wiggle: `from_witx!`'s `witx` paths are relative to the
//! caller's CARGO_MANIFEST_DIR.

#[macro_export]
macro_rules! from_witx {
    ({ witx: [$p:literal] }) => {
        pub const WITX: &str = include_str!(concat!(env!("CARGO_MANIFEST_DIR"), "/", $p));
    };
}
