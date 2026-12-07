use std::path::Path;

use animations::{AnimationsPlugin, ParsedSceneSpec, clean_error};
use friday_ext_common::manifest::{
    load_index_entry, load_manifest, verify_matches_manifest, verify_tools_match_index,
};
use friday_plugin_abi::Plugin;
use serde_json::json;

type TestResult = Result<(), Box<dyn std::error::Error>>;

fn repo_root() -> Result<&'static Path, Box<dyn std::error::Error>> {
    Path::new(env!("CARGO_MANIFEST_DIR"))
        .ancestors()
        .nth(3)
        .ok_or_else(|| "missing workspace root".into())
}

#[test]
fn describe_matches_manifest_and_index_tools() -> TestResult {
    let manifest = load_manifest(repo_root()?, "animations")?;
    let described = AnimationsPlugin::new().describe(1);
    verify_matches_manifest(&described, &manifest)?;
    let index = load_index_entry(repo_root()?, "animations")?
        .ok_or("animations missing from index.json")?;
    verify_tools_match_index(&described, &index)?;
    let tool = described.tools.first().ok_or("missing animations tool")?;
    assert!(tool.narrates);
    assert!(!tool.voice);
    Ok(())
}

#[test]
fn empty_request_returns_error() {
    let reply =
        AnimationsPlugin::new().call("animations_animate", json!({ "request": " " }), false);
    assert_eq!(
        reply.get("error"),
        Some(&json!("Say what you want to animate."))
    );
}

#[test]
fn parses_scene_spec_and_strips_code_fence() -> TestResult {
    let raw = r#"{"title":"Pythagoras","narration":["Watch the squares."],"code":"```python\nfrom manimlib import *\nclass FridayScene(Scene):\n    pass\n```"}"#;
    let spec = ParsedSceneSpec::parse(raw, "pythagoras").map_err(|e| e.to_string())?;
    assert_eq!(spec.title, "Pythagoras");
    assert_eq!(spec.narration, vec!["Watch the squares."]);
    assert!(spec.code.starts_with("from manimlib import *"));
    assert!(!spec.code.contains("```"));
    Ok(())
}

#[test]
fn rejects_scene_without_friday_scene_class() {
    let raw = r#"{"title":"Bad","narration":[],"code":"from manimlib import *\nclass Other(Scene): pass"}"#;
    assert!(ParsedSceneSpec::parse(raw, "bad").is_err());
}

#[test]
fn cleans_ansi_and_progress_noise() {
    let raw = "\u{001B}[31mError: bad syntax\u{001B}[0m\nAnimation 0: 100%|###| 5/5 [00:01<00:00, 5.0it/s]\npkg_resources is deprecated\nline 2";
    assert_eq!(clean_error(raw), "Error: bad syntax\nline 2");
}
