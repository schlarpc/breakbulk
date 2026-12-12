/// What this copy of `app` was built with.
///
/// ```
/// assert!(app::describe().starts_with("app"));
/// ```
pub fn describe() -> String {
    let gui = if cfg!(feature = "gui") { "gui" } else { "nogui" };
    format!("app {gui} {}", rt::features())
}
