/// The features this copy of `shared` was built with, and the set's length.
pub fn features() -> String {
    let set: Vec<&str> = [
        ("fa", cfg!(feature = "fa")),
        ("fb", cfg!(feature = "fb")),
        ("fdev", cfg!(feature = "fdev")),
        ("fwin", cfg!(feature = "fwin")),
    ]
    .into_iter()
    .filter_map(|(f, on)| on.then_some(f))
    .collect();
    let set = if set.is_empty() {
        "none".to_owned()
    } else {
        set.join("+")
    };
    let mut buf = itoa::Buffer::new();
    format!("{set} {}", buf.format(set.len()))
}

/// How many features this copy was built with, for C callers.
#[no_mangle]
pub extern "C" fn shared_feature_count() -> u32 {
    [
        cfg!(feature = "fa"),
        cfg!(feature = "fb"),
        cfg!(feature = "fdev"),
        cfg!(feature = "fwin"),
    ]
    .into_iter()
    .filter(|on| *on)
    .count() as u32
}
