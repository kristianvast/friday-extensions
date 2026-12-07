mod archive;
mod download;
mod engines;
mod runtime;

use std::sync::{Arc, Mutex, PoisonError};

use friday_plugin_abi::{DescribeReply, HostClient, Plugin, export_plugin};
use serde_json::{Value, json};

use crate::runtime::ManagedRuntime;

#[derive(Debug, Default)]
pub struct LocalModelsPlugin {
    active: Mutex<Option<Arc<ManagedRuntime>>>,
}

impl LocalModelsPlugin {
    pub fn new() -> Self {
        Self::default()
    }

    fn stop_active(&self) -> Option<String> {
        let prev = {
            let mut guard = self.active.lock().unwrap_or_else(PoisonError::into_inner);
            guard.take()
        };
        if let Some(session) = prev {
            let lease = session.lease().to_owned();
            session.shutdown();
            return Some(lease);
        }
        None
    }
}

impl Plugin for LocalModelsPlugin {
    fn describe(&self, _friday_version: u32) -> DescribeReply {
        DescribeReply {
            tools: Vec::new(),
            instructions: None,
            tick: None,
            uses: vec!["provider".to_owned()],
        }
    }

    fn call(&self, _tool: &str, _arguments: Value, _spoken: bool) -> Value {
        json!({ "error": "Local Models exposes no tools." })
    }

    fn load(&self, lease: &str) -> Value {
        if lease.is_empty() {
            return json!({ "error": "Missing provider lease." });
        }
        let _old_lease = self.stop_active();
        match ManagedRuntime::start(lease.to_owned()) {
            Ok(session) => {
                let mut guard = self.active.lock().unwrap_or_else(PoisonError::into_inner);
                *guard = Some(session);
                json!({ "note": "Loading local models; downloading missing files..." })
            }
            Err(error) => json!({ "error": error }),
        }
    }

    fn unload(&self) -> Value {
        if let Some(lease) = self.stop_active() {
            let _cleared = HostClient.call_value(&json!({ "op": "model", "lease": lease }));
        }
        json!({})
    }
}

export_plugin!(LocalModelsPlugin, LocalModelsPlugin::new);
