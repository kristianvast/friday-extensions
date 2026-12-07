use std::path::Path;
use std::sync::{Arc, Mutex, PoisonError};

use friday_agents::FridayAgentsPlugin;
use friday_ext_common::manifest::{
    load_index_entry, load_manifest, verify_matches_manifest, verify_tools_match_index,
};
use friday_ext_common::test_host::install_test_host;
use friday_plugin_abi::Plugin;
use serde_json::{Value, json};

type TestResult = Result<(), Box<dyn std::error::Error>>;

fn repo_root() -> Result<&'static Path, Box<dyn std::error::Error>> {
    Path::new(env!("CARGO_MANIFEST_DIR"))
        .ancestors()
        .nth(3)
        .ok_or_else(|| "missing workspace root".into())
}

#[test]
fn describe_matches_manifest_and_index() -> TestResult {
    let manifest = load_manifest(repo_root()?, "friday-agents")?;
    let described = FridayAgentsPlugin.describe(1);
    verify_matches_manifest(&described, &manifest)?;
    let index = load_index_entry(repo_root()?, "friday-agents")?
        .ok_or("friday-agents missing from index.json")?;
    verify_tools_match_index(&described, &index)?;
    assert!(described.tools.iter().all(|t| t.voice && !t.narrates));
    Ok(())
}

#[test]
fn tool_calls_dispatch_expected_host_ops() {
    let seen: Arc<Mutex<Vec<Value>>> = Arc::new(Mutex::new(Vec::new()));
    let seen_cb = Arc::clone(&seen);
    let _host = install_test_host(move |req| {
        seen_cb
            .lock()
            .unwrap_or_else(PoisonError::into_inner)
            .push(req.clone());
        json!({ "ok": true, "op": req.get("op") })
    });

    let plugin = FridayAgentsPlugin;
    let list_res = plugin.call("friday_agents_tasks", json!({}), true);
    let read_res = plugin.call("friday_agents_tasks", json!({ "id": "job-7" }), true);
    let reply_res = plugin.call(
        "friday_agents_reply",
        json!({ "id": "job-7", "text": "go ahead" }),
        true,
    );
    let answer_res = plugin.call(
        "friday_agents_answer",
        json!({ "id": "job-7", "answers": [{ "question_id": "q1", "selected": ["Yes"] }] }),
        true,
    );
    let bad = plugin.call("friday_agents_unknown", json!({}), true);

    assert_eq!(list_res.get("op"), Some(&json!("tasks")));
    assert_eq!(read_res.get("op"), Some(&json!("read")));
    assert_eq!(reply_res.get("op"), Some(&json!("reply")));
    assert_eq!(answer_res.get("op"), Some(&json!("answer")));
    assert!(bad.get("error").is_some());

    let recorded = seen.lock().unwrap_or_else(PoisonError::into_inner);
    assert_eq!(recorded.len(), 4);
    assert_eq!(
        recorded.get(1),
        Some(&json!({ "op": "read", "id": "job-7", "limit": 8 }))
    );
    assert_eq!(
        recorded.get(2),
        Some(&json!({ "op": "reply", "id": "job-7", "text": "go ahead" }))
    );
}
