//! C interface used by the Swift app. See `include/veyra_core.h`.

use crate::api::Core;
use serde_json::{json, Value};
use std::ffi::{c_char, CStr, CString};
use std::panic::{catch_unwind, AssertUnwindSafe};

fn into_c(s: String) -> *mut c_char {
    CString::new(s.replace('\0', "")).map_or(std::ptr::null_mut(), CString::into_raw)
}

/// # Safety
/// `ptr` must be null or a valid NUL-terminated string.
unsafe fn text(ptr: *const c_char) -> String {
    if ptr.is_null() {
        String::new()
    } else {
        CStr::from_ptr(ptr).to_string_lossy().into_owned()
    }
}

fn error_json(code: Option<i64>, message: &str) -> String {
    json!({ "error": { "code": code, "message": message } }).to_string()
}

/// Opens the engine on `data_dir`. Returns null on failure and, if `error` is
/// not null, a message there to free with `vy_string_free`.
///
/// # Safety
/// `data_dir` must be a valid NUL-terminated string; `error` null or writable.
#[no_mangle]
pub unsafe extern "C" fn vy_open(data_dir: *const c_char, error: *mut *mut c_char) -> *mut Core {
    let dir = text(data_dir);
    match catch_unwind(|| Core::open(dir)) {
        Ok(Ok(core)) => Box::into_raw(Box::new(core)),
        Ok(Err(e)) => {
            if !error.is_null() {
                *error = into_c(e.message);
            }
            std::ptr::null_mut()
        }
        Err(_) => {
            if !error.is_null() {
                *error = into_c("the engine crashed while opening".into());
            }
            std::ptr::null_mut()
        }
    }
}

/// Calls `method` with JSON `args`. Returns `{"ok": <result>}` or
/// `{"error": {"code": n|null, "message": "..."}}`, to free with
/// `vy_string_free`. Safe to call from any thread.
///
/// # Safety
/// `core` must come from `vy_open`; the strings must be NUL-terminated.
#[no_mangle]
pub unsafe extern "C" fn vy_call(core: *const Core, method: *const c_char, args: *const c_char) -> *mut c_char {
    if core.is_null() {
        return into_c(error_json(None, "engine not open"));
    }
    into_c(call_json(&*core, &text(method), &text(args)))
}

/// What `vy_call` does, for callers that aren't C (the Android app's JNI
/// library, android/engine).
pub fn call_json(core: &Core, method: &str, args: &str) -> String {
    let args: Value = if args.is_empty() {
        Value::Object(Default::default())
    } else {
        match serde_json::from_str(args) {
            Ok(v) => v,
            Err(e) => return error_json(None, &format!("bad arguments: {e}")),
        }
    };
    match catch_unwind(AssertUnwindSafe(|| core.call(method, &args))) {
        Ok(Ok(v)) => json!({ "ok": v }).to_string(),
        Ok(Err(e)) => error_json(e.code, &e.message),
        Err(_) => error_json(None, &format!("the engine crashed in {method}")),
    }
}

/// # Safety
/// `s` must be null or a string returned by this library.
#[no_mangle]
pub unsafe extern "C" fn vy_string_free(s: *mut c_char) {
    if !s.is_null() {
        drop(CString::from_raw(s));
    }
}
