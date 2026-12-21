fn main() {
    println!(
        "{} {} {} {}",
        nb::NUL as u32,
        nb::BYTES.len(),
        nb::DATA.trim(),
        nb::INTRO.trim()
    );
}
