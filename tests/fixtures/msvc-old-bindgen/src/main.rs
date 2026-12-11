#![allow(non_camel_case_types)]

include!(concat!(env!("OUT_DIR"), "/bindings.rs"));

fn main() {
    let p = pair {
        first: 40,
        second: 2,
    };
    println!(
        "pair: size={} sum={}",
        std::mem::size_of::<pair>(),
        i64::from(p.first) + p.second
    );
}
