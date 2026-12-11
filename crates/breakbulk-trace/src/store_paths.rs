//! Store paths built for the planning machine and the units' builds of
//! them (`breakbulk-plan --store-path PLANNING=UNIT`), as the planner
//! passes them to the shim in [`crate::names::STORE_PATHS_ENV`]: one
//! `PLANNING=UNIT` pair per line.

/// The pairs as the variable's value.
pub fn encode(pairs: &[(String, String)]) -> String {
    pairs
        .iter()
        .map(|(p, u)| format!("{p}={u}"))
        .collect::<Vec<_>>()
        .join("\n")
}

/// The variable's value as pairs; lines without `=` are skipped.
pub fn decode(value: &str) -> Vec<(String, String)> {
    value
        .lines()
        .filter_map(|l| l.split_once('='))
        .map(|(p, u)| (p.to_owned(), u.to_owned()))
        .collect()
}

/// `s` with each planning path as the units' build of it.
pub fn to_unit(s: &str, pairs: &[(String, String)]) -> String {
    pairs
        .iter()
        .fold(s.to_owned(), |acc, (p, u)| acc.replace(p.as_str(), u))
}

/// `s` with each units' path as the planning machine's build of it.
pub fn to_planning(s: &str, pairs: &[(String, String)]) -> String {
    pairs
        .iter()
        .fold(s.to_owned(), |acc, (p, u)| acc.replace(u.as_str(), p))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn round_trip() {
        let pairs = vec![
            (
                "/nix/store/a-clippy".to_owned(),
                "/nix/store/b-clippy".to_owned(),
            ),
            (
                "/nix/store/c-rustc".to_owned(),
                "/nix/store/d-rustc".to_owned(),
            ),
        ];
        assert_eq!(decode(&encode(&pairs)), pairs);
        let w = "/nix/store/a-clippy/bin/clippy-driver";
        assert_eq!(to_unit(w, &pairs), "/nix/store/b-clippy/bin/clippy-driver");
        assert_eq!(to_planning(&to_unit(w, &pairs), &pairs), w);
    }
}
