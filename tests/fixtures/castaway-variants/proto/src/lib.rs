/// The protocol's version.
///
/// ```
/// assert_eq!(proto::VERSION, 1);
/// ```
pub const VERSION: u32 = 1;

pub fn describe() -> String {
    format!("proto {VERSION} {}", rt::features())
}
