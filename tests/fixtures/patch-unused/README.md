A workspace whose `[patch]` entries nothing depends on, so Cargo.lock lists
them as `[[patch.unused]]`: consumer/ depends on `a` from a git repository
(repo/) and patches, unused, `unused` from the same git source, `unused`
again from the same repository at a `rev` (a git source it uses nothing
else from), the path crate localp/, and the crates.io crate r. r/ stands in
for crates.io's r, which `crateSources` supplies. repo/ stands in for the
fetched tree; tests/patch-unused commits it as file:///build/gitdep for real
Cargo. The unused crates fail to compile, so building one would fail.
