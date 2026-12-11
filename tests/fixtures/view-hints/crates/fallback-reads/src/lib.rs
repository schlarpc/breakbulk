//! Reads a file in its own package directory, which a `sources` function
//! can leave out of its view. Its `CARGO_MANIFEST_DIR` outside an include
//! makes source prediction fall back to that view.

pub const DIR: &str = env!("CARGO_MANIFEST_DIR");
pub const DATA: &str = include_str!("../data.txt");
