//! Reads a file outside its package at run time and fails without naming
//! it, as `unwrap` on an I/O error does.

#[test]
fn reads_at_run_time() {
    let data = std::fs::read_to_string(concat!("../../shared/", "data.txt")).unwrap();
    assert_eq!(data.trim(), unnamed_reads::answer().to_string());
}
