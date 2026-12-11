#[test]
fn literal() {
    let one = std::fs::read_to_string(concat!(env!("CARGO_MANIFEST_DIR"), "/src/bin/one.rs"));
    assert!(one.unwrap().contains("np::answer"));
}
