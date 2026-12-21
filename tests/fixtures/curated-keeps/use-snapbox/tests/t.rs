// `file![…]` is relative to this file, through the topmost directory
// with a Cargo.toml above the compile's CARGO_MANIFEST_DIR: the test
// compile's view path, which the run reads.
#[test]
fn greeting() {
    snapbox::assert_data_eq!(use_snapbox::greeting(), snapbox::file!["snapshots/greeting.txt"]);
}
