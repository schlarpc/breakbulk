//! A helper the integration test starts, which, like deno's `test_server`,
//! finds the repository from its own path: it prints the marker file.
fn main() {
    let root = locate::root_path();
    print!(
        "{}",
        std::fs::read_to_string(root.join("repo-marker.txt")).unwrap()
    );
}
