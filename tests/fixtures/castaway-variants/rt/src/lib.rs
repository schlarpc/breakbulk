include!(concat!(env!("OUT_DIR"), "/count.rs"));

/// The features this copy of `rt` was built with.
///
/// ```
/// assert!(rt::features().ends_with(&rt::COUNT.to_string()));
/// ```
pub fn features() -> String {
    let set: Vec<&str> = [
        ("sync", cfg!(feature = "sync")),
        ("time", cfg!(feature = "time")),
        ("net", cfg!(feature = "net")),
        ("fs", cfg!(feature = "fs")),
        ("multi", cfg!(feature = "multi")),
    ]
    .into_iter()
    .filter_map(|(f, on)| on.then_some(f))
    .collect();
    let set = if set.is_empty() { "none".to_owned() } else { set.join("+") };
    format!("{set} {COUNT}")
}
