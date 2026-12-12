const ASSETS: &str = concat!(env!("CARGO_MANIFEST_DIR"), "/assets");

fn main() {
    println!("assets: {ASSETS}");
    println!("{}", words::WORDS);
}
