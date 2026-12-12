/// A dependency of `a` without features: `-p a` and `-p base` build it
/// alike but for `CARGO_PRIMARY_PACKAGE`, so with one `-C metadata`.
pub fn name() -> &'static str {
    include!(concat!(env!("OUT_DIR"), "/name.rs"))
}
