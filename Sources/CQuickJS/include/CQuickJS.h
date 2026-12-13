#ifndef RUNE_CQUICKJS_H
#define RUNE_CQUICKJS_H
#include "../vendor/quickjs.h"

#ifdef __cplusplus
extern "C" {
#endif

// No QuickJS libc bindings or module loader are linked. Each VM owns its
// allocator, interrupts, promise rejection observer and opaque token class.
typedef struct RuneJSState RuneJSState;
RuneJSState *rjs_create(size_t max_bytes, size_t max_stack);
void rjs_destroy(RuneJSState *s);
JSContext *rjs_context(RuneJSState *s);
JSRuntime *rjs_runtime(RuneJSState *s);
size_t rjs_bytes(const RuneJSState *s);
void rjs_begin(RuneJSState *s, double seconds);
void rjs_end(RuneJSState *s);
bool rjs_set_host(RuneJSState *s, bool host);
bool rjs_timed_out(RuneJSState *s);
bool rjs_out_of_memory(const RuneJSState *s);
double rjs_now(void);

JSValue rjs_token(RuneJSState *s, uint64_t bits);
bool rjs_token_bits(RuneJSState *s, JSValueConst value, uint64_t *bits);
bool rjs_plain_object(RuneJSState *s, JSValueConst value);
JSValue rjs_eval(JSContext *ctx, const char *source, size_t length, const char *file, bool compile_only);
JSValue rjs_new_error(JSContext *ctx, const char *message, bool type_error);
JSValue rjs_invalid_call(JSContext *ctx);
JSValue rjs_get(JSContext *ctx, JSValueConst obj, const char *key, size_t length);
int rjs_define(JSContext *ctx, JSValueConst obj, const char *key, size_t length, JSValueConst value);
int rjs_keys(JSContext *ctx, JSValueConst obj, JSPropertyEnum **table, uint32_t *count);

static inline JSValue rjs_undefined(void) { return JS_UNDEFINED; }
static inline JSValue rjs_null(void) { return JS_NULL; }
static inline JSValue rjs_exception(void) { return JS_EXCEPTION; }
static inline bool rjs_as_bool(JSValueConst v) { return JS_VALUE_GET_BOOL(v) != 0; }
static inline double rjs_as_double(JSValueConst v) {
    return JS_VALUE_GET_TAG(v) == JS_TAG_INT ? JS_VALUE_GET_INT(v) : JS_VALUE_GET_FLOAT64(v);
}
static inline uintptr_t rjs_identity(JSValueConst v) {
    return JS_IsObject(v) ? (uintptr_t)JS_VALUE_GET_PTR(v) : 0;
}
static inline bool rjs_is_bytes(JSValueConst v) {
    return JS_GetTypedArrayType(v) == JS_TYPED_ARRAY_UINT8 || JS_IsArrayBuffer(v);
}

const unsigned char *rjs_prelude(size_t *length);
const char *rjs_parser(void);
const char *rjs_transform(void);
const char *rjs_psbc_compiler(void);

#ifdef __cplusplus
}
#endif
#endif
