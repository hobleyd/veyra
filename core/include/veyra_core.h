// C interface to the Rust engine (core/src/ffi.rs).

#ifndef VEYRA_CORE_H
#define VEYRA_CORE_H

typedef struct VYCore VYCore;

// Opens the engine with its database and files under `data_dir`. Returns NULL
// on failure, with a message in *error (if error is not NULL) to release with
// vy_string_free. The engine lives for the rest of the process.
VYCore *vy_open(const char *data_dir, char **error);

// Calls `method` with `args` (a JSON object, or NULL for none). Blocks; call it
// off the main thread. Returns {"ok": <result>} or
// {"error": {"code": <int or null>, "message": "..."}}, to release with
// vy_string_free. Methods are listed in core/src/api.rs.
char *vy_call(const VYCore *core, const char *method, const char *args);

void vy_string_free(char *s);

#endif
