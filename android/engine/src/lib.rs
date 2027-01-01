//! The two functions NativeEngine.kt calls. Everything crosses as JSON text,
//! as it does for the iPhone app (core/src/ffi.rs).

use jni::objects::{JClass, JString};
use jni::sys::{jlong, jstring};
use jni::JNIEnv;
use std::panic::{catch_unwind, AssertUnwindSafe};
use veyra_core::{api::Core, ffi::call_json};

fn text(env: &mut JNIEnv, s: &JString) -> String {
    env.get_string(s).map(Into::into).unwrap_or_default()
}

/// Opens the engine on a folder. Throws an IOException if it can't. It lives
/// for the rest of the process.
#[no_mangle]
pub extern "system" fn Java_au_com_sharpblue_veyra_tv_core_NativeEngine_open(
    mut env: JNIEnv,
    _class: JClass,
    dir: JString,
) -> jlong {
    let dir = text(&mut env, &dir);
    let message = match catch_unwind(AssertUnwindSafe(|| Core::open(dir))) {
        Ok(Ok(core)) => return Box::into_raw(Box::new(core)) as jlong,
        Ok(Err(e)) => e.message,
        Err(_) => "the engine crashed while opening".into(),
    };
    let _ = env.throw_new("java/io/IOException", message);
    0
}

/// # Safety
/// `core` must come from `open`.
#[no_mangle]
pub unsafe extern "system" fn Java_au_com_sharpblue_veyra_tv_core_NativeEngine_call(
    mut env: JNIEnv,
    _class: JClass,
    core: jlong,
    method: JString,
    args: JString,
) -> jstring {
    let (method, args) = (text(&mut env, &method), text(&mut env, &args));
    let answer = call_json(&*(core as *const Core), &method, &args);
    env.new_string(answer).map_or(std::ptr::null_mut(), |s| s.into_raw())
}
