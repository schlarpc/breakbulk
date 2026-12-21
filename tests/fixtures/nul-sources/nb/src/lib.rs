mod raw;

pub use raw::{BYTES, DATA, NUL};

pub const INTRO: &str = include_str!("../examples/intro.md");

#[cfg(test)]
mod tests {
    #[test]
    fn nul() {
        assert_eq!(super::NUL, '\0');
        assert_eq!(super::BYTES, b"a\0b");
    }
}
