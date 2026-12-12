//! The records `breakbulk-shim` writes (`breakbulk_trace::record`), and
//! the `cargo metadata` JSON.

use std::collections::HashMap;
use std::path::{Path, PathBuf};
use std::sync::OnceLock;

use serde::Deserialize;

use crate::{Error, bail};

pub use breakbulk_trace::record::{Mode, Record, RecordOutput, StubMarker};

/// Read every record in `dir`, ordered by file name. The order carries no
/// meaning; it only makes failures reproducible.
pub fn read_records(dir: &Path) -> Result<Vec<Record>, Error> {
    let mut names: Vec<String> = std::fs::read_dir(dir)
        .map_err(|e| Error(format!("reading {}: {e}", dir.display())))?
        .filter_map(|e| e.ok())
        .map(|e| e.file_name().to_string_lossy().into_owned())
        .filter(|n| {
            n.ends_with(".json")
                && !n.starts_with('.')
                && n != breakbulk_trace::names::METADATA_FILE
        })
        .collect();
    names.sort();
    names
        .into_iter()
        .map(|n| {
            let p = dir.join(&n);
            let text = std::fs::read_to_string(&p)
                .map_err(|e| Error(format!("reading {}: {e}", p.display())))?;
            let mut r = Record::parse(&text).map_err(|e| Error(format!("{}: {e}", p.display())))?;
            r.file = n;
            Ok(r)
        })
        .collect()
}

/// The parts of `cargo metadata --format-version 1` the planner reads.
#[derive(Clone, Debug, Deserialize)]
pub struct Metadata {
    pub packages: Vec<Package>,
    pub workspace_members: Vec<String>,
    pub workspace_root: String,
    /// Null with `--no-deps`.
    #[serde(default)]
    pub resolve: Option<Resolve>,
    /// Lookups by id and directory, made on first use: every record and
    /// unit looks its package up, and a scan per lookup grows with the
    /// workspace squared.
    #[serde(skip)]
    index: OnceLock<PackageIndex>,
}

#[derive(Clone, Debug)]
struct PackageIndex {
    /// Each id's first package.
    by_id: HashMap<String, usize>,
    /// Each directory's first package.
    by_dir: HashMap<String, usize>,
    /// Each package's directory resolved through symlinks, when it exists.
    canonical: Vec<Option<PathBuf>>,
    /// Each resolved directory's first package.
    by_canonical: HashMap<PathBuf, usize>,
    /// Each resolve node's index by id.
    nodes: HashMap<String, usize>,
}

#[derive(Clone, Debug, Deserialize)]
pub struct Resolve {
    pub nodes: Vec<ResolveNode>,
}

#[derive(Clone, Debug, Deserialize)]
pub struct ResolveNode {
    pub id: String,
    #[serde(default)]
    pub deps: Vec<NodeDep>,
}

#[derive(Clone, Debug, Deserialize)]
pub struct NodeDep {
    pub pkg: String,
    #[serde(default)]
    pub dep_kinds: Vec<DepKindInfo>,
}

#[derive(Clone, Debug, Deserialize)]
pub struct DepKindInfo {
    pub kind: Option<String>,
    pub target: Option<String>,
}

#[derive(Clone, Debug, Deserialize)]
pub struct Package {
    pub id: String,
    pub name: String,
    pub version: String,
    pub source: Option<String>,
    pub manifest_path: String,
    pub targets: Vec<Target>,
    #[serde(default)]
    pub links: Option<String>,
    #[serde(default)]
    pub rust_version: Option<String>,
}

#[derive(Clone, Debug, Deserialize)]
pub struct Target {
    pub name: String,
    pub kind: Vec<String>,
    pub crate_types: Vec<String>,
    pub src_path: String,
    #[serde(default)]
    pub doctest: bool,
}

impl Package {
    /// The package directory: the manifest's parent.
    pub fn dir(&self) -> &str {
        self.manifest_path
            .strip_suffix("/Cargo.toml")
            .unwrap_or(&self.manifest_path)
    }

    pub fn is_path(&self) -> bool {
        self.source.is_none()
    }
}

impl Target {
    pub fn is_lib(&self) -> bool {
        !self.kind.iter().any(|k| {
            matches!(
                k.as_str(),
                "bin" | "example" | "test" | "bench" | "custom-build"
            )
        })
    }
    pub fn has_kind(&self, k: &str) -> bool {
        self.kind.iter().any(|x| x == k)
    }
}

impl Metadata {
    pub fn read(path: &Path) -> Result<Metadata, Error> {
        let text = std::fs::read_to_string(path)
            .map_err(|e| Error(format!("reading {}: {e}", path.display())))?;
        serde_json::from_str(&text).map_err(|e| Error(format!("{}: {e}", path.display())))
    }

    fn index(&self) -> &PackageIndex {
        self.index.get_or_init(|| {
            fn first<K: std::hash::Hash + Eq>(
                keys: impl Iterator<Item = (usize, K)>,
            ) -> HashMap<K, usize> {
                let mut m = HashMap::new();
                for (i, k) in keys {
                    m.entry(k).or_insert(i);
                }
                m
            }
            let canonical: Vec<Option<PathBuf>> = self
                .packages
                .iter()
                .map(|p| std::fs::canonicalize(p.dir()).ok())
                .collect();
            let nodes = self.resolve.as_ref().map_or(&[][..], |r| &r.nodes[..]);
            PackageIndex {
                by_id: first(self.packages.iter().map(|p| p.id.clone()).enumerate()),
                by_dir: first(self.packages.iter().map(|p| p.dir().to_owned()).enumerate()),
                by_canonical: first(
                    canonical
                        .iter()
                        .enumerate()
                        .filter_map(|(i, c)| Some((i, c.clone()?))),
                ),
                nodes: first(nodes.iter().map(|n| n.id.clone()).enumerate()),
                canonical,
            }
        })
    }

    pub fn package(&self, id: &str) -> Result<&Package, Error> {
        match self.index().by_id.get(id) {
            Some(&i) => Ok(&self.packages[i]),
            None => bail!("package {id} is not in `cargo metadata`"),
        }
    }

    /// The `i`th package's directory resolved through symlinks, if it
    /// exists.
    pub fn canonical_dir(&self, i: usize) -> Option<&Path> {
        self.index().canonical[i].as_deref()
    }

    /// The resolve node of the package `id`.
    pub fn node(&self, id: &str) -> Option<&ResolveNode> {
        let i = *self.index().nodes.get(id)?;
        self.resolve.as_ref().map(|r| &r.nodes[i])
    }

    /// The package whose directory is `dir` (a `CARGO_MANIFEST_DIR`), or
    /// whose directory resolves to the same one through symlinks.
    pub fn package_at(&self, dir: &str) -> Result<&Package, Error> {
        let dir = dir.trim_end_matches('/');
        let index = self.index();
        let canon = std::fs::canonicalize(dir)
            .ok()
            .and_then(|c| index.by_canonical.get(&c).copied());
        match index
            .by_dir
            .get(dir)
            .copied()
            .into_iter()
            .chain(canon)
            .min()
        {
            Some(i) => Ok(&self.packages[i]),
            None => bail!("no package in `cargo metadata` has the directory {dir}"),
        }
    }
}
