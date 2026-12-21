use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicUsize, Ordering};

use super::*;

/// A view: files written under a temporary directory, removed on drop.
struct View(PathBuf);

impl View {
    fn new(files: &[(&str, &str)]) -> View {
        static N: AtomicUsize = AtomicUsize::new(0);
        let n = N.fetch_add(1, Ordering::Relaxed);
        let p =
            std::env::temp_dir().join(format!("breakbulk-predict-test-{}-{n}", std::process::id()));
        let _ = std::fs::remove_dir_all(&p);
        for (f, text) in files {
            let path = p.join(f);
            std::fs::create_dir_all(path.parent().unwrap()).unwrap();
            std::fs::write(path, text).unwrap();
        }
        std::fs::create_dir_all(&p).unwrap();
        View(p)
    }

    fn path(&self) -> &Path {
        &self.0
    }
}

impl Drop for View {
    fn drop(&mut self) {
        let _ = std::fs::remove_dir_all(&self.0);
    }
}

fn files(p: &Prediction) -> Vec<&str> {
    p.files.iter().map(String::as_str).collect()
}

fn reasons(f: &[Fallback]) -> Vec<&Reason> {
    f.iter().map(|f| &f.reason).collect()
}

/// The crate root `c/src/lib.rs` of package `c`.
fn lib(files: &[(&str, &str)]) -> Prediction {
    let v = View::new(files);
    predict_crate(v.path(), "c/src/lib.rs", "c", &CrateOptions::default())
}

#[test]
fn module_tree_follows_rustc_ownership() {
    let p = lib(&[
        ("c/Cargo.toml", ""),
        ("c/README.md", ""),
        ("c/src/lib.rs", "mod a; pub mod c;"),
        // a.rs is not a mod.rs file: its submodules are in a/.
        ("c/src/a.rs", "mod b;"),
        ("c/src/a/b.rs", ""),
        ("c/src/b.rs", "// not a's b"),
        ("c/src/c/mod.rs", "mod d;"),
        ("c/src/c/d.rs", ""),
        ("c/src/unused.rs", ""),
    ]);
    assert_eq!(
        files(&p),
        [
            "c/src/a.rs",
            "c/src/a/b.rs",
            "c/src/c/d.rs",
            "c/src/c/mod.rs",
            "c/src/lib.rs"
        ]
    );
    assert!(p.fallback.is_empty());
}

#[test]
fn both_candidates_are_kept() {
    // rustc fails with E0761 when both exist; the view keeps both so that
    // it still does.
    let p = lib(&[
        ("c/src/lib.rs", "mod x;"),
        ("c/src/x.rs", ""),
        ("c/src/x/mod.rs", ""),
    ]);
    assert_eq!(files(&p), ["c/src/lib.rs", "c/src/x.rs", "c/src/x/mod.rs"]);
}

#[test]
fn cfg_out_module_is_kept_when_it_exists() {
    let p = lib(&[
        (
            "c/src/lib.rs",
            "#[cfg(windows)] mod win; #[cfg(unix)] mod nix;",
        ),
        ("c/src/win.rs", ""),
    ]);
    assert_eq!(files(&p), ["c/src/lib.rs", "c/src/win.rs"]);
}

#[test]
fn path_attribute_is_relative_to_the_module_directory() {
    let p = lib(&[
        ("c/src/lib.rs", "mod a;"),
        // In a/… a non-mod-rs file, #[path] is relative to src/, not src/a/.
        ("c/src/a.rs", "#[path = \"impl/x.rs\"] mod x;"),
        // A #[path] file is a mod.rs file: its submodules are siblings.
        ("c/src/impl/x.rs", "mod y;"),
        ("c/src/impl/y.rs", ""),
        // The default candidates are not loaded when #[path] is plain.
        ("c/src/a/x.rs", ""),
    ]);
    assert_eq!(
        files(&p),
        [
            "c/src/a.rs",
            "c/src/impl/x.rs",
            "c/src/impl/y.rs",
            "c/src/lib.rs"
        ]
    );
}

#[test]
fn cfg_attr_path_keeps_every_alternative() {
    let p = lib(&[
        (
            "c/src/lib.rs",
            r#"
            #[cfg_attr(target_arch = "x86_64", path = "arch/x86.rs")]
            #[cfg_attr(all(unix, feature = "a"), cfg_attr(target_os = "linux", path = "arch/linux.rs"))]
            mod arch;
            "#,
        ),
        ("c/src/arch/x86.rs", ""),
        ("c/src/arch/linux.rs", ""),
        ("c/src/arch.rs", ""),
    ]);
    assert_eq!(
        files(&p),
        [
            "c/src/arch.rs",
            "c/src/arch/linux.rs",
            "c/src/arch/x86.rs",
            "c/src/lib.rs"
        ]
    );
}

#[test]
fn inline_modules_push_their_directory() {
    let p = lib(&[
        (
            "c/src/lib.rs",
            "mod a; mod outer { mod inner { mod x; } } #[path = \"p\"] mod q { mod y; }",
        ),
        ("c/src/outer/inner/x.rs", ""),
        ("c/src/p/y.rs", ""),
        // In a non-mod-rs file the relative offset comes first: a/n/z.rs.
        ("c/src/a.rs", "mod n { mod z; }"),
        ("c/src/a/n/z.rs", ""),
    ]);
    assert_eq!(
        files(&p),
        [
            "c/src/a.rs",
            "c/src/a/n/z.rs",
            "c/src/lib.rs",
            "c/src/outer/inner/x.rs",
            "c/src/p/y.rs"
        ]
    );
}

#[test]
fn module_files_in_blocks_need_a_path() {
    let p = lib(&[
        (
            "c/src/lib.rs",
            "fn f() { mod nope; #[path = \"yes.rs\"] mod yes; }",
        ),
        ("c/src/nope.rs", ""),
        ("c/src/yes.rs", ""),
    ]);
    assert_eq!(files(&p), ["c/src/lib.rs", "c/src/yes.rs"]);
}

#[test]
fn includes() {
    let p = lib(&[
        (
            "c/src/lib.rs",
            r#"
            #![doc = include_str!("../README.md")]
            #![cfg_attr(docsrs, doc = include_str!("../docs/extra.md"))]
            #![debugger_visualizer(natvis_file = "../c.natvis")]
            const A: &str = include_str!("data/a.txt");
            const B: &[u8] = std::include_bytes!(concat!(env!("CARGO_MANIFEST_DIR"), "/assets/b.bin"));
            const C: &str = include_str!(concat!(env!("OUT_DIR"), "/gen.txt"));
            include!(concat!(env!("OUT_DIR"), "/gen.rs"));
            include!("parts/p.rs");
            "#,
        ),
        // An included file's includes and modules are relative to it.
        (
            "c/src/parts/p.rs",
            "const D: &str = include_str!(\"d.txt\"); mod m;",
        ),
        ("c/src/parts/m.rs", ""),
        ("c/src/m.rs", ""),
    ]);
    assert_eq!(
        files(&p),
        [
            "c/README.md",
            "c/assets/b.bin",
            "c/c.natvis",
            "c/docs/extra.md",
            "c/src/data/a.txt",
            "c/src/lib.rs",
            "c/src/parts/d.txt",
            "c/src/parts/m.rs",
            "c/src/parts/p.rs"
        ]
    );
    assert!(p.fallback.is_empty(), "{:?}", p.fallback);
}

#[test]
fn included_expression_file() {
    let p = lib(&[
        ("c/src/lib.rs", "const T: [u8; 2] = include!(\"t.in\");"),
        ("c/src/t.in", "[1, 2]"),
    ]);
    assert_eq!(files(&p), ["c/src/lib.rs", "c/src/t.in"]);
    assert!(p.fallback.is_empty());
}

#[test]
fn non_literal_include_falls_back() {
    let p = lib(&[(
        "c/src/lib.rs",
        "const A: &str = include_str!(env!(\"DATA\"));",
    )]);
    assert_eq!(
        reasons(&p.fallback),
        [&Reason::NonLiteralInclude("include_str".into())]
    );
}

#[test]
fn include_under_a_variable_the_build_script_generates() {
    use crate::view::{Kind, Outcome, ViewSpec, outcome};
    let script = r#"
        fn main() {
            let out = std::env::var("OUT_DIR").unwrap();
            println!("cargo:rustc-env=ISLE_DIR={out}");
            println!("cargo::rustc-env=GEN={}/gen", out);
            println!("cargo:rerun-if-changed=build.rs");
        }
    "#;
    let lib = r#"
        include!(concat!(env!("ISLE_DIR"), "/isle_x64.rs"));
        const G: &str = include_str!(concat!(env!("GEN"), "/g.txt"));
    "#;
    let spec = |v: &View, build_script: Option<&str>| ViewSpec {
        key: "src:c#lib/c".into(),
        view: v.path().display().to_string(),
        fallback: None,
        package_dir: "c".into(),
        kind: Kind::Crate,
        test: false,
        root: "c/src/lib.rs".into(),
        keep: vec![],
        build_script: build_script.map(Into::into),
        path_arguments: Default::default(),
    };
    let v = View::new(&[("c/build.rs", script), ("c/src/lib.rs", lib)]);
    assert_eq!(
        build_script_env(v.path(), "c/build.rs", "c"),
        BTreeSet::from(["GEN".to_owned(), "ISLE_DIR".to_owned()])
    );
    assert!(
        matches!(outcome(&spec(&v, Some("c/build.rs"))), Outcome::Files(f) if f.iter().collect::<Vec<_>>() == ["c/src/lib.rs"])
    );
    // Without the script, or with one that never names OUT_DIR, the
    // variable may name anything.
    assert!(matches!(
        outcome(&spec(&v, None)),
        Outcome::Fallback(r) if r.len() == 2
    ));
    let v = View::new(&[
        (
            "c/build.rs",
            r#"fn main() { println!("cargo:rustc-env=ISLE_DIR=/x"); println!("cargo:rustc-env=GEN=/y"); }"#,
        ),
        ("c/src/lib.rs", lib),
    ]);
    assert!(matches!(
        outcome(&spec(&v, Some("c/build.rs"))),
        Outcome::Fallback(r) if r.len() == 2
    ));
}

#[test]
fn modules_in_macro_arguments_expand_in_place() {
    let p = lib(&[
        (
            "c/src/lib.rs",
            r#"
            cfg_if::cfg_if! {
                if #[cfg(unix)] {
                    #[path = "sys/unix.rs"] mod imp;
                } else {
                    mod other;
                    mod nested { mod deep; }
                    const X: &str = include_str!("x.txt");
                }
            }
            "#,
        ),
        ("c/src/sys/unix.rs", ""),
        ("c/src/other.rs", ""),
        ("c/src/nested/deep.rs", ""),
    ]);
    assert_eq!(
        files(&p),
        [
            "c/src/lib.rs",
            "c/src/nested/deep.rs",
            "c/src/other.rs",
            "c/src/sys/unix.rs",
            "c/src/x.txt"
        ]
    );
    assert!(p.fallback.is_empty());
}

#[test]
fn macro_rules_bodies_are_opaque() {
    let p = lib(&[(
        "c/src/lib.rs",
        "macro_rules! m { ($n:ident) => { mod $n; } } macro_rules! t { () => { mod types; } }",
    )]);
    assert_eq!(
        reasons(&p.fallback),
        [&Reason::MacroGeneratedMod, &Reason::InMacroRules]
    );
    // A macro_rules body with neither is fine.
    let p = lib(&[("c/src/lib.rs", "macro_rules! m { () => { fn f() {} } }")]);
    assert!(p.fallback.is_empty());
}

fn rules(rs: &[(&str, &[&str], &[&str])]) -> CrateOptions {
    CrateOptions {
        test: true,
        path_arguments: rs
            .iter()
            .map(|(name, relative_to, paths)| {
                let strings = |v: &[&str]| v.iter().map(|s| s.to_string()).collect();
                (
                    name.to_string(),
                    PathArgument {
                        relative_to: strings(relative_to),
                        paths: strings(paths),
                    },
                )
            })
            .collect(),
        ..Default::default()
    }
}

#[test]
fn path_arguments_name_files() {
    let v = View::new(&[
        (
            "c/src/lib.rs",
            r#"
            #[derive(Parser)]
            #[grammar = "g.pest"]
            #[grammar = "top.pest"]
            #[cfg_attr(feature = "x", grammar = "x.pest")]
            #[grammar_inline = "a = { \"a\" }"]
            struct P;
            wit_bindgen::generate!({ world: "w", path: "../shared/wit" });
            mod t;
            "#,
        ),
        (
            "c/src/t.rs",
            r#"
            #[rstest]
            fn each(#[files("tests/data/*.toml")] #[base_dir = "fixtures"] p: PathBuf) {
                snapbox::assert_data_eq!(run(), snapbox::file!["snaps/out.svg": TermSvg]);
                let _ = file!();
            }
            #[testing_macros::fixture("*.js")]
            fn js(p: PathBuf) {}
            "#,
        ),
        ("c/src/g.pest", ""),
        ("c/src/x.pest", ""),
        ("c/top.pest", ""),
        ("c/src/top.pest", ""),
        ("c/src/snaps/out.svg", ""),
        ("c/tests/data/a.toml", ""),
        ("c/fixtures/f", ""),
        ("c/wit/w.wit", ""),
        ("shared/wit/w.wit", ""),
        ("c/README.md", ""),
    ]);
    let opts = rules(&[
        ("grammar", &[".", "src"], &[]),
        ("generate", &["."], &["wit"]),
        ("files", &["."], &[]),
        ("base_dir", &["."], &[]),
        ("file", &["file"], &[]),
        ("fixture", &["."], &[]),
    ]);
    let p = predict_crate(v.path(), "c/src/lib.rs", "c", &opts);
    assert_eq!(
        files(&p),
        [
            // `fixture("*.js")` globs the whole package directory.
            "c",
            "c/fixtures",
            "c/src/g.pest",
            "c/src/lib.rs",
            "c/src/snaps/out.svg",
            "c/src/t.rs",
            "c/src/top.pest",
            "c/src/x.pest",
            "c/tests/data",
            "c/top.pest",
            "c/wit",
            "shared/wit",
        ]
    );
    assert!(p.fallback.is_empty(), "{:?}", p.fallback);
    // Without the entries, none of them.
    let p = predict_crate(v.path(), "c/src/lib.rs", "c", &CrateOptions::default());
    assert_eq!(files(&p), ["c/src/lib.rs", "c/src/t.rs"]);
    // In a `macro_rules!` body, the file is wherever the macro is used.
    let v = View::new(&[(
        "c/src/lib.rs",
        r#"macro_rules! m { ($p:literal) => { file![$p] } }"#,
    )]);
    let p = predict_crate(v.path(), "c/src/lib.rs", "c", &opts);
    assert_eq!(reasons(&p.fallback), [&Reason::InMacroRules]);
}

#[test]
fn quoted_tokens_are_not_read() {
    // A proc macro's output: the include expands in the crate that uses
    // the macro, and `env!` there names that crate's directory.
    let p = lib(&[(
        "c/src/lib.rs",
        r#"
        fn f(path: &str) -> TokenStream {
            let a = quote!(include!(#path););
            let b = quote::quote_spanned!(span=> mod gen; const D: &str = env!("CARGO_MANIFEST_DIR"););
            let c: syn::Expr = parse_quote! { include_str!(concat!(#path, "/x")) };
            wrap!(quote! { include!(#path); })
        }
        "#,
    )]);
    assert_eq!(files(&p), ["c/src/lib.rs"]);
    assert!(p.fallback.is_empty(), "{:?}", p.fallback);
}

#[test]
fn literals_do_not_confuse_the_parser() {
    let p = lib(&[
        (
            "c/src/lib.rs",
            "const S: &str = r#\"mod fake; { include_str!(\"x\") \"#; const C: char = '{'; mod real;",
        ),
        ("c/src/real.rs", ""),
        ("c/src/fake.rs", ""),
    ]);
    assert_eq!(files(&p), ["c/src/lib.rs", "c/src/real.rs"]);
}

#[test]
fn parse_failure_falls_back() {
    let p = lib(&[("c/src/lib.rs", "fn f( {")]);
    assert!(matches!(reasons(&p.fallback)[..], [Reason::Parse(_)]));
}

#[test]
fn paths_outside_the_view_are_dropped() {
    let p = lib(&[(
        "c/src/lib.rs",
        "const A: &str = include_str!(\"../../../outside\");",
    )]);
    assert_eq!(files(&p), ["c/src/lib.rs"]);
    assert!(p.fallback.is_empty());
}

fn run(files: &[(&str, &str)]) -> RunPrediction {
    let v = View::new(files);
    predict_build_script_run(v.path(), "c/build.rs", "c")
}

#[test]
fn run_declares_literal_paths() {
    let r = run(&[
        (
            "c/build.rs",
            r#"
            include!("../common/build_common.rs");
            fn main() {
                println!("cargo:rerun-if-changed=build.rs");
                println!("cargo::rerun-if-changed=proto/");
                println!("cargo:rerun-if-env-changed=CC");
            }
            "#,
        ),
        (
            "common/build_common.rs",
            "fn common() { println!(\"cargo:rerun-if-changed=../common/x.h\"); }",
        ),
    ]);
    assert_eq!(
        r.declared.iter().collect::<Vec<_>>(),
        ["c/build.rs", "c/proto", "common/x.h"]
    );
    assert!(r.fallback.is_empty(), "{:?}", r.fallback);
}

#[test]
fn run_with_only_env_directives_declares_nothing() {
    let r = run(&[(
        "c/build.rs",
        "fn main() { println!(\"cargo:rerun-if-env-changed=X\"); }",
    )]);
    assert!(r.declared.is_empty());
    assert!(r.fallback.is_empty());
}

#[test]
fn run_without_directives_needs_the_whole_package() {
    let r = run(&[("c/build.rs", "fn main() {}")]);
    assert_eq!(reasons(&r.fallback), [&Reason::NoRerunIf]);
}

#[test]
fn run_with_computed_paths_falls_back() {
    let r = run(&[(
        "c/build.rs",
        r#"fn main() { for p in ["a", "b"] { println!("cargo:rerun-if-changed={p}"); } }"#,
    )]);
    assert!(matches!(
        reasons(&r.fallback)[..],
        [Reason::NonLiteralRerunIfChanged(_)]
    ));
    let r = run(&[(
        "c/build.rs",
        r#"fn main() { println!("cargo:{}={}", "rerun-if-changed", "x"); }"#,
    )]);
    assert!(matches!(
        reasons(&r.fallback)[..],
        [Reason::UnreadableRerunIfChanged(_), Reason::NoRerunIf]
    ));
}

#[test]
fn run_paths_from_string_consts() {
    let r = run(&[(
        "c/build.rs",
        r#"
        const DATA: &str = "data/products.toml";
        static DIR: &'static str = "proto";
        fn main() {
            println!("cargo::rerun-if-changed={DATA}");
            println!("cargo:rerun-if-changed={DIR}/{{x}}.proto");
        }
        "#,
    )]);
    assert_eq!(
        r.declared.iter().collect::<Vec<_>>(),
        ["c/data/products.toml", "c/proto/{x}.proto"]
    );
    assert!(r.fallback.is_empty(), "{:?}", r.fallback);
    // Not a binding of the name, a positional or formatted argument, a
    // name two consts give different values, or a const of another type.
    for body in [
        r#"const P: &str = "a"; fn main() { let P = "b"; println!("cargo:rerun-if-changed={P}"); }"#,
        r#"const P: &str = "a"; fn main() { println!("cargo:rerun-if-changed={}", P); }"#,
        r#"const P: &str = "a"; fn main() { println!("cargo:rerun-if-changed={P:?}"); }"#,
        r#"const P: &str = "a"; mod m { const P: &str = "b"; } fn main() { println!("cargo:rerun-if-changed={P}"); }"#,
        r#"const P: u8 = 1; fn main() { println!("cargo:rerun-if-changed={P}"); }"#,
    ] {
        let r = run(&[("c/build.rs", body)]);
        assert!(
            matches!(
                reasons(&r.fallback)[..],
                [Reason::NonLiteralRerunIfChanged(_)]
            ),
            "{body}: {:?}",
            r
        );
    }
}

fn tree(dir: &Path) -> Vec<String> {
    fn walk(base: &Path, at: &Path, out: &mut Vec<String>) {
        let mut es: Vec<_> = std::fs::read_dir(at)
            .unwrap()
            .map(|e| e.unwrap().path())
            .collect();
        es.sort();
        for p in es {
            let rel = p.strip_prefix(base).unwrap().display().to_string();
            let m = p.symlink_metadata().unwrap();
            if m.file_type().is_symlink() {
                out.push(format!(
                    "{rel} -> {}",
                    std::fs::read_link(&p).unwrap().display()
                ));
            } else if m.is_dir() {
                out.push(format!("{rel}/"));
                walk(base, &p, out);
            } else {
                out.push(rel);
            }
        }
    }
    let mut out = Vec::new();
    walk(dir, dir, &mut out);
    out
}

#[test]
fn predicted_view_keeps_predicted_and_kept_paths() {
    use crate::view::{Kind, Outcome, ViewSpec, materialize, outcome};
    let v = View::new(&[
        ("c/Cargo.toml", ""),
        ("c/README.md", "# c"),
        ("c/src/lib.rs", "mod a;"),
        ("c/src/a.rs", ""),
        ("c/data/x.txt", ""),
        ("c/data/sub/y.txt", ""),
    ]);
    std::os::unix::fs::symlink("a.rs", v.path().join("c/src/link.rs")).unwrap();
    let spec = ViewSpec {
        key: "src:c#lib/c".into(),
        view: v.path().display().to_string(),
        fallback: None,
        package_dir: "c".into(),
        kind: Kind::Crate,
        test: false,
        root: "c/src/lib.rs".into(),
        keep: vec!["c/data".into(), "c/src/link.rs".into(), "c/missing".into()],
        build_script: None,
        path_arguments: Default::default(),
    };
    let Outcome::Files(files) = outcome(&spec) else {
        panic!("fell back")
    };
    let out = View::new(&[]);
    let dest = out.path().join("v");
    materialize(v.path(), "c", &files, &dest).unwrap();
    assert_eq!(
        tree(&dest),
        [
            "c/",
            "c/data/",
            "c/data/sub/",
            "c/data/sub/y.txt",
            "c/data/x.txt",
            "c/src/",
            "c/src/a.rs",
            "c/src/lib.rs",
            "c/src/link.rs -> a.rs"
        ]
    );
    // The package directory stays when nothing in it is kept.
    let empty = out.path().join("e");
    materialize(v.path(), "c", &Default::default(), &empty).unwrap();
    assert_eq!(tree(&empty), ["c/"]);
}

#[test]
fn predicted_view_falls_back() {
    use crate::view::{Kind, Outcome, ViewSpec, outcome};
    let v = View::new(&[("c/build.rs", "fn main() {}")]);
    let spec = ViewSpec {
        key: "src:c#run/custom-build/build-script-build".into(),
        view: v.path().display().to_string(),
        fallback: None,
        package_dir: "c".into(),
        kind: Kind::Run,
        test: false,
        root: "c/build.rs".into(),
        keep: vec![],
        build_script: None,
        path_arguments: Default::default(),
    };
    assert!(matches!(outcome(&spec), Outcome::Fallback(r) if r.len() == 1));
}

#[test]
fn manifest_dir_outside_an_include_falls_back() {
    for src in [
        r#"pub const F: &str = concat!(env!("CARGO_MANIFEST_DIR"), "/tests/f.txt");"#,
        r#"pub fn f() -> Option<&'static str> { option_env!("CARGO_MANIFEST_DIR") }"#,
        r#"pub fn f() -> String { format!("{}/x", env!("CARGO_MANIFEST_DIR")) }"#,
        r#"macro_rules! d { () => { env!("CARGO_MANIFEST_DIR") } }"#,
    ] {
        let v = View::new(&[("c/src/lib.rs", src)]);
        let p = predict_crate(v.path(), "c/src/lib.rs", "c", &CrateOptions::default());
        assert_eq!(
            reasons(&p.fallback),
            [&Reason::ManifestDirInOutput],
            "{src}"
        );
    }
    // In an include's path it names a file to read, nothing more.
    let v = View::new(&[
        (
            "c/src/lib.rs",
            r#"pub const F: &str = include_str!(concat!(env!("CARGO_MANIFEST_DIR"), "/d.txt"));"#,
        ),
        ("c/d.txt", ""),
    ]);
    let p = predict_crate(v.path(), "c/src/lib.rs", "c", &CrateOptions::default());
    assert!(p.fallback.is_empty());
    assert!(p.files.contains("c/d.txt"));
}

#[test]
fn cfg_false_for_the_compile_is_not_read() {
    let v = View::new(&[
        (
            "c/src/lib.rs",
            r#"
            #[cfg(test)] mod tests;
            #[cfg(all(test, unix))] const D: &str = env!("CARGO_MANIFEST_DIR");
            #[cfg(not(not(test)))] const T: &str = include_str!("t.txt");
            #[cfg(not(test))] const N: &str = include_str!("n.txt");
            #[cfg(any(test, unix))] const U: &str = include_str!("u.txt");
            #[cfg_attr(test, path = "x_test.rs")] mod x;
            mod inner;
            pub struct S;
            impl S {
                #[cfg(test)]
                fn d() -> &'static str { env!("CARGO_MANIFEST_DIR") }
            }
            pub fn f() {
                #[cfg(test)]
                let _ = option_env!("CARGO_MANIFEST_DIR");
            }
            cfg_if::cfg_if! {
                if #[cfg(test)] {
                    const E: &str = env!("CARGO_MANIFEST_DIR");
                } else {
                    const E: &str = include_str!("e.txt");
                }
            }
            "#,
        ),
        (
            "c/src/tests.rs",
            r#"const D: &str = env!("CARGO_MANIFEST_DIR");"#,
        ),
        ("c/src/x.rs", ""),
        ("c/src/x_test.rs", ""),
        (
            "c/src/inner.rs",
            r#"#![cfg(test)] const D: &str = env!("CARGO_MANIFEST_DIR");"#,
        ),
    ]);
    let p = predict_crate(v.path(), "c/src/lib.rs", "c", &CrateOptions::default());
    assert!(p.fallback.is_empty(), "{:?}", p.fallback);
    assert_eq!(
        files(&p),
        [
            "c/src/e.txt",
            "c/src/inner.rs",
            "c/src/lib.rs",
            "c/src/n.txt",
            "c/src/u.txt",
            "c/src/x.rs"
        ]
    );
    // A test compile reads them, and not the `cfg(not(test))` include.
    let p = predict_crate(
        v.path(),
        "c/src/lib.rs",
        "c",
        &CrateOptions {
            test: true,
            ..Default::default()
        },
    );
    assert_eq!(
        reasons(&p.fallback),
        [&Reason::ManifestDirInOutput; 6],
        "{:?}",
        p.fallback
    );
    assert_eq!(
        files(&p),
        [
            "c/src/e.txt",
            "c/src/inner.rs",
            "c/src/lib.rs",
            "c/src/t.txt",
            "c/src/tests.rs",
            "c/src/u.txt",
            "c/src/x_test.rs"
        ]
    );
}

#[test]
fn explain_reports_paths_and_fallbacks() {
    use crate::view::{Kind, ViewSpec, explain};
    let v = View::new(&[
        ("c/Cargo.toml", ""),
        ("c/build.rs", "fn main() {}"),
        (
            "c/src/lib.rs",
            "mod a; const N: &str = include_str!(\"N\");",
        ),
        ("c/src/a.rs", ""),
    ]);
    std::os::unix::fs::symlink("../../N", v.path().join("c/src/N")).unwrap();
    let spec = |key: &str, kind, root: &str| ViewSpec {
        key: key.into(),
        view: v.path().display().to_string(),
        fallback: None,
        package_dir: "c".into(),
        kind,
        test: false,
        root: root.into(),
        keep: vec!["c/missing".into(), "c/Cargo.toml".into()],
        build_script: None,
        path_arguments: Default::default(),
    };
    let report = explain(&[
        spec(
            "src:c#run/custom-build/build-script-build",
            Kind::Run,
            "c/build.rs",
        ),
        spec("src:c#lib/c", Kind::Crate, "c/src/lib.rs"),
    ]);
    assert_eq!(
        report,
        "src:c#lib/c: predicted, 4 paths\n  c/Cargo.toml (kept)\n  c/src/N (a symbolic link to \
         `../../N`, not in the view)\n  c/src/a.rs\n  c/src/lib.rs\n\
         src:c#run/custom-build/build-script-build: whole view\n  \
         c/build.rs: the build script prints no `rerun-if-changed` or `rerun-if-env-changed`, so Cargo treats the whole package as its input\n"
    );
}

#[test]
fn nar_of_a_small_tree() {
    // Checked against `nix-store --dump` of the same tree.
    let v = View::new(&[("d/f", "x")]);
    std::os::unix::fs::symlink("f", v.path().join("d/l")).unwrap();
    let n = crate::view::nar(&v.path().join("d")).unwrap();
    let mut expect = Vec::new();
    for s in [
        &b"nix-archive-1"[..],
        b"(",
        b"type",
        b"directory",
        b"entry",
        b"(",
        b"name",
        b"f",
        b"node",
        b"(",
        b"type",
        b"regular",
        b"contents",
        b"x",
        b")",
        b")",
        b"entry",
        b"(",
        b"name",
        b"l",
        b"node",
        b"(",
        b"type",
        b"symlink",
        b"target",
        b"f",
        b")",
        b")",
        b")",
    ] {
        expect.extend_from_slice(&(s.len() as u64).to_le_bytes());
        expect.extend_from_slice(s);
        expect.extend(std::iter::repeat_n(0u8, (8 - s.len() % 8) % 8));
    }
    assert_eq!(n, expect);
}
