use std::collections::BTreeSet;
use std::fs;
use std::path::Path;

use friday_plugin_abi::DescribeReply;
use serde::Deserialize;

#[derive(Debug, Clone, Deserialize)]
pub struct ExtensionManifest {
    pub id: String,
    pub name: String,
    pub author: String,
    pub summary: String,
    pub version: String,
    #[serde(default)]
    pub tools: Vec<String>,
    #[serde(default)]
    pub instructions: Option<String>,
    #[serde(default)]
    pub tick: Option<bool>,
    #[serde(default)]
    pub uses: Vec<String>,
}

#[derive(Debug, Clone, Deserialize)]
pub struct IndexEntry {
    pub id: String,
    pub version: String,
    #[serde(default)]
    pub tools: Vec<String>,
    #[serde(default)]
    pub instructions: Option<String>,
    #[serde(default)]
    pub tick: Option<bool>,
    #[serde(default)]
    pub uses: Vec<String>,
}

#[derive(Debug, Clone, Deserialize)]
struct StoreIndex {
    extensions: Vec<IndexEntry>,
}

pub fn load_manifest(repo_root: &Path, id: &str) -> Result<ExtensionManifest, String> {
    let path = repo_root.join("extensions").join(id).join("extension.json");
    let raw = fs::read_to_string(&path)
        .map_err(|err| format!("failed to read {}: {err}", path.display()))?;
    serde_json::from_str(&raw).map_err(|err| format!("failed to parse {}: {err}", path.display()))
}

pub fn load_index_entry(repo_root: &Path, id: &str) -> Result<Option<IndexEntry>, String> {
    let path = repo_root.join("index.json");
    let raw = fs::read_to_string(&path)
        .map_err(|err| format!("failed to read {}: {err}", path.display()))?;
    let index: StoreIndex = serde_json::from_str(&raw)
        .map_err(|err| format!("failed to parse {}: {err}", path.display()))?;
    Ok(index.extensions.into_iter().find(|entry| entry.id == id))
}

pub fn verify_matches_manifest(
    described: &DescribeReply,
    manifest: &ExtensionManifest,
) -> Result<(), String> {
    let prefix = format!("{}_", manifest.id.replace('-', "_"));
    let mut declared_tools = BTreeSet::new();
    for tool in &described.tools {
        if !tool.name.starts_with(&prefix) {
            return Err(format!(
                "tool '{}' does not start with '{prefix}'",
                tool.name
            ));
        }
        if !declared_tools.insert(tool.name.clone()) {
            return Err(format!("duplicate tool '{}'", tool.name));
        }
    }
    let listed_tools: BTreeSet<String> = manifest.tools.iter().cloned().collect();
    if declared_tools != listed_tools {
        return Err(format!(
            "tools mismatch: declared={declared_tools:?}, manifest={listed_tools:?}"
        ));
    }
    let declared_uses: BTreeSet<String> = described.uses.iter().cloned().collect();
    let listed_uses: BTreeSet<String> = manifest.uses.iter().cloned().collect();
    if declared_uses != listed_uses {
        return Err(format!(
            "uses mismatch: declared={declared_uses:?}, manifest={listed_uses:?}"
        ));
    }
    let declared_inst = described.instructions.as_deref().unwrap_or("");
    let listed_inst = manifest.instructions.as_deref().unwrap_or("");
    if declared_inst != listed_inst {
        return Err(format!(
            "instructions mismatch:\n  declared: {declared_inst:?}\n  manifest: {listed_inst:?}"
        ));
    }
    let declared_tick = described.tick.is_some_and(|t| t > 0.0);
    let listed_tick = manifest.tick.unwrap_or(false);
    if declared_tick != listed_tick {
        return Err(format!(
            "tick mismatch: declared={declared_tick}, manifest={listed_tick}"
        ));
    }
    Ok(())
}

pub fn verify_tools_match_index(
    described: &DescribeReply,
    entry: &IndexEntry,
) -> Result<(), String> {
    let declared_tools: BTreeSet<String> = described.tools.iter().map(|t| t.name.clone()).collect();
    let index_tools: BTreeSet<String> = entry.tools.iter().cloned().collect();
    if declared_tools != index_tools {
        return Err(format!(
            "index.json tools mismatch for '{}': declared={declared_tools:?}, index={index_tools:?}",
            entry.id
        ));
    }
    Ok(())
}
