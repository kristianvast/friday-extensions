use std::ffi::{CStr, c_char, c_void};
use std::sync::{Arc, Mutex, MutexGuard, PoisonError, RwLock};

use friday_plugin_abi::{alloc_c_string, free_c_string, register_host_v2};
use serde_json::{Value, json};

type HandlerFn = Arc<dyn Fn(&Value) -> Value + Send + Sync>;

static TEST_LOCK: Mutex<()> = Mutex::new(());
static HANDLER: RwLock<Option<HandlerFn>> = RwLock::new(None);

#[derive(Debug)]
pub struct TestHostGuard {
    _lock: MutexGuard<'static, ()>,
}

impl Drop for TestHostGuard {
    fn drop(&mut self) {
        let mut guard = HANDLER.write().unwrap_or_else(PoisonError::into_inner);
        *guard = None;
    }
}

pub fn install_test_host<F>(handler: F) -> TestHostGuard
where
    F: Fn(&Value) -> Value + Send + Sync + 'static,
{
    let lock = TEST_LOCK.lock().unwrap_or_else(PoisonError::into_inner);
    {
        let mut guard = HANDLER.write().unwrap_or_else(PoisonError::into_inner);
        *guard = Some(Arc::new(handler));
    }
    register_host_v2(
        std::ptr::without_provenance_mut(1),
        test_host_callback,
        test_host_free,
    );
    TestHostGuard { _lock: lock }
}

unsafe extern "C" fn test_host_callback(_ctx: *mut c_void, request: *const c_char) -> *mut c_char {
    if request.is_null() {
        return alloc_c_string(r#"{"error":"null test request"}"#);
    }
    // SAFETY: [Category 8 — FFI] `HostClient::call_value` passes a valid NUL-terminated C string.
    let bytes = unsafe { CStr::from_ptr(request) }.to_bytes();
    let parsed: Value = serde_json::from_slice(bytes).unwrap_or_else(|_| json!({}));
    let handler = HANDLER
        .read()
        .unwrap_or_else(PoisonError::into_inner)
        .clone();
    let reply = match handler {
        Some(func) => func(&parsed),
        None => json!({ "error": "no test host installed" }),
    };
    let encoded = serde_json::to_string(&reply).unwrap_or_else(|_| "{}".to_owned());
    alloc_c_string(&encoded)
}

unsafe extern "C" fn test_host_free(ptr: *mut c_char) {
    // SAFETY: [Category 12 — Free] `ptr` came from `alloc_c_string` in `test_host_callback`.
    unsafe { free_c_string(ptr) };
}
