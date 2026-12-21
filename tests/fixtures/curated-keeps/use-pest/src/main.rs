use pest::Parser;
use pest_derive::Parser;

// pest_derive reads the grammar from CARGO_MANIFEST_DIR, else from its
// `src/` (here).
#[derive(Parser)]
#[grammar = "words.pest"]
struct Words;

fn main() {
    let pairs = Words::parse(Rule::words, "mac pest").unwrap();
    let n = pairs.flatten().filter(|p| p.as_rule() == Rule::word).count();
    println!("{n} words");
}
