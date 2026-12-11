use std::path::Path;

#[test]
fn computed() {
    let two = std::fs::read_to_string(Path::new(env!("CARGO_MANIFEST_DIR")).join("src/bin/two.rs"));
    assert!(two.unwrap().contains("one.rs"));
}
