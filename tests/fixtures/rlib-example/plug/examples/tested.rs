fn main() {
    println!("tested {}", plug::plug());
}

#[test]
fn plugs() {
    assert_eq!(plug::plug(), 42);
}
