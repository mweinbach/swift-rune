#include "include/CQuickJS.h"
#include <math.h>
#include <stddef.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#ifdef _WIN32
#include <windows.h>
#endif

struct RuneJSState {
    JSRuntime *rt;
    JSContext *ctx;
    size_t limit, bytes;
    JSClassID token_class, object_class;
    double deadline, seconds, start_cpu, host_cpu, host_wall, entered_cpu, entered_wall;
    bool wall_only, in_host;
    bool timeout, oom;
};

// QuickJS needs the allocation size even on WASI and platforms that have no
// malloc_usable_size. Keep a max-aligned prefix and charge arenas once, when
// they are actually reserved. Failed realloc never changes the previous block.
typedef union {
    size_t size;
    max_align_t alignment;
} Allocation;

static size_t allocation_size(const void *ptr) {
    return ptr ? ((const Allocation *)ptr)[-1].size : 0;
}

static void release(void *opaque, void *ptr) {
    if (!ptr) return;
    RuneJSState *s = opaque;
    s->bytes -= sizeof(Allocation) + allocation_size(ptr);
    free((Allocation *)ptr - 1);
}

static void *resize(void *opaque, void *ptr, size_t size) {
    RuneJSState *s = opaque;
    if (!size) {
        release(opaque, ptr);
        return NULL;
    }
    size_t old = ptr ? allocation_size(ptr) + sizeof(Allocation) : 0;
    size_t remaining = s->limit - (s->bytes - old);
    if (remaining < sizeof(Allocation) || size > remaining - sizeof(Allocation)) {
        s->oom = true;
        return NULL;
    }
    Allocation *block = realloc(ptr ? (Allocation *)ptr - 1 : NULL, sizeof(Allocation) + size);
    if (!block) {
        s->oom = true;
        return NULL;
    }
    block->size = size;
    s->bytes = s->bytes - old + sizeof(Allocation) + size;
    return block + 1;
}

static void *allocate(void *opaque, size_t size) { return resize(opaque, NULL, size); }

static void *allocate_zeroed(void *opaque, size_t count, size_t size) {
    if (size && count > SIZE_MAX / size) return NULL;
    void *ptr = allocate(opaque, count * size);
    if (ptr) memset(ptr, 0, count * size);
    return ptr;
}

double rjs_now(void) {
#ifdef _WIN32
    LARGE_INTEGER ticks, frequency;
    QueryPerformanceFrequency(&frequency);
    QueryPerformanceCounter(&ticks);
    return (double)ticks.QuadPart / (double)frequency.QuadPart;
#else
    struct timespec ts;
    if (clock_gettime(CLOCK_MONOTONIC, &ts) != 0) return INFINITY;
    return (double)ts.tv_sec + (double)ts.tv_nsec * 1e-9;
#endif
}

// PsychoScript's thread CPU clock excludes host calls and scheduler stalls.
// A second limit bounds CPU time including the host and time spent waiting
// inside host calls. WASI has a monotonic clock but no per-thread CPU clock.
static double thread_time(void) {
#ifdef _WIN32
    FILETIME created, exited, kernel, user;
    if (GetThreadTimes(GetCurrentThread(), &created, &exited, &kernel, &user)) {
        double high = (double)kernel.dwHighDateTime + (double)user.dwHighDateTime;
        return (high * 4294967296.0 + kernel.dwLowDateTime + user.dwLowDateTime) * 1e-7;
    }
#elif defined(CLOCK_THREAD_CPUTIME_ID) && !defined(__wasi__)
    struct timespec ts;
    if (!clock_gettime(CLOCK_THREAD_CPUTIME_ID, &ts))
        return (double)ts.tv_sec + (double)ts.tv_nsec * 1e-9;
#endif
    return -1;
}

static double meter(RuneJSState *s) {
    if (s->wall_only) return rjs_now();
    double t = thread_time();
    if (t < 0) s->timeout = true;
    return t;
}

bool rjs_set_host(RuneJSState *s, bool host) {
    bool previous = s->in_host;
    if (s->deadline <= 0 || previous == host) return previous;
    double now = rjs_now(), cpu = meter(s);
    if (previous) {
        s->host_cpu += cpu - s->entered_cpu;
        s->host_wall += now - s->entered_wall;
    } else {
        s->entered_cpu = cpu;
        s->entered_wall = now;
    }
    s->in_host = host;
    return previous;
}

bool rjs_timed_out(RuneJSState *s) {
    if (s->deadline > 0) {
        double now = rjs_now();
        if (now >= s->deadline) {
            double cpu = meter(s);
            double total = cpu - s->start_cpu;
            double used = total - s->host_cpu - (s->in_host ? cpu - s->entered_cpu : 0);
            double waited = s->host_wall + (s->in_host ? now - s->entered_wall : 0);
            double backstop = s->seconds * 10;
            double remaining = fmin(s->seconds - used, backstop - fmax(total, waited));
            if (remaining <= 0 || !isfinite(now)) s->timeout = true;
            else s->deadline = now + remaining;
        }
    }
    return s->timeout;
}

static int interrupt(JSContext *ctx, void *opaque) {
    (void)ctx;
    RuneJSState *s = opaque;
    return s->oom || rjs_timed_out(s);
}

void rjs_begin(RuneJSState *s, double seconds) {
    JS_UpdateStackTop(s->rt);
    s->in_host = false;
    s->seconds = seconds;
    s->host_cpu = s->host_wall = 0;
    s->start_cpu = thread_time();
    s->wall_only = s->start_cpu < 0;
    if (s->wall_only) s->start_cpu = rjs_now();
    s->deadline = rjs_now() + seconds;
}
void rjs_end(RuneJSState *s) { s->deadline = 0; }
bool rjs_out_of_memory(const RuneJSState *s) { return s->oom; }
size_t rjs_bytes(const RuneJSState *s) { return s->bytes; }
JSContext *rjs_context(RuneJSState *s) { return s->ctx; }
JSRuntime *rjs_runtime(RuneJSState *s) { return s->rt; }

static void free_token(JSRuntime *rt, JSValueConst val) {
    js_free_rt(rt, JS_GetOpaque(val, JS_GetClassID(val)));
}

RuneJSState *rjs_create(size_t max_bytes, size_t max_stack) {
    RuneJSState *s = calloc(1, sizeof(*s));
    if (!s) return NULL;
    // Construct intrinsics first. A tiny user limit must fail cleanly, even
    // inside allocations used by the engine to initialize its own errors.
    s->limit = SIZE_MAX;
    const JSMallocFunctions allocator = {
        allocate_zeroed, allocate, release, resize, allocation_size
    };
    s->rt = JS_NewRuntime2(&allocator, s);
    if (!s->rt) goto failed;
    JS_SetCanBlock(s->rt, false);
    JS_SetMaxStackSize(s->rt, max_stack);
    JS_SetInterruptHandler(s->rt, interrupt, s);
    s->ctx = JS_NewContext(s->rt);
    if (!s->ctx) goto failed;
    const JSClassDef token = { .class_name = "RuneToken", .finalizer = free_token };
    JS_NewClassID(s->rt, &s->token_class);
    if (JS_NewClass(s->rt, s->token_class, &token) < 0) goto failed;
    JSValue plain = JS_NewObject(s->ctx);
    if (JS_IsException(plain)) goto failed;
    s->object_class = JS_GetClassID(plain);
    JS_FreeValue(s->ctx, plain);
    if (s->bytes > max_bytes) goto failed;
    s->limit = max_bytes;
    return s;
failed:
    rjs_destroy(s);
    return NULL;
}

void rjs_destroy(RuneJSState *s) {
    if (!s) return;
    s->limit = SIZE_MAX;
    if (s->rt) {
        JS_SetInterruptHandler(s->rt, NULL, NULL);
        JS_SetHostPromiseRejectionTracker(s->rt, NULL, NULL);
    }
    if (s->ctx) {
        JS_SetContextOpaque(s->ctx, NULL);
        JS_FreeContext(s->ctx);
    }
    if (s->rt) JS_FreeRuntime(s->rt);
    free(s);
}

JSValue rjs_token(RuneJSState *s, uint64_t bits) {
    JSValue value = JS_NewObjectProtoClass(s->ctx, JS_NULL, s->token_class);
    if (JS_IsException(value)) return value;
    uint64_t *data = js_malloc(s->ctx, sizeof(bits));
    if (!data) {
        JS_FreeValue(s->ctx, value);
        return JS_EXCEPTION;
    }
    *data = bits;
    JS_SetOpaque(value, data);
    JS_PreventExtensions(s->ctx, value);
    return value;
}

bool rjs_token_bits(RuneJSState *s, JSValueConst value, uint64_t *bits) {
    const uint64_t *data = JS_GetOpaque(value, s->token_class);
    if (!data) return false;
    *bits = *data;
    return true;
}

bool rjs_plain_object(RuneJSState *s, JSValueConst value) {
    return JS_GetClassID(value) == s->object_class;
}

JSValue rjs_eval(JSContext *ctx, const char *source, size_t length, const char *file, bool compile_only) {
    return JS_Eval(ctx, source, length, file, JS_EVAL_TYPE_GLOBAL | (compile_only ? JS_EVAL_FLAG_COMPILE_ONLY : 0));
}

JSValue rjs_new_error(JSContext *ctx, const char *message, bool type_error) {
    return type_error ? JS_NewTypeError(ctx, "%s", message) : JS_NewPlainError(ctx, "%s", message);
}

JSValue rjs_invalid_call(JSContext *ctx) {
    return JS_ThrowTypeError(ctx, "host function is no longer available");
}

JSValue rjs_get(JSContext *ctx, JSValueConst obj, const char *key, size_t length) {
    JSAtom atom = JS_NewAtomLen(ctx, key, length);
    if (atom == JS_ATOM_NULL) return JS_EXCEPTION;
    JSValue result = JS_GetProperty(ctx, obj, atom);
    JS_FreeAtom(ctx, atom);
    return result;
}

int rjs_define(JSContext *ctx, JSValueConst obj, const char *key, size_t length, JSValueConst value) {
    JSAtom atom = JS_NewAtomLen(ctx, key, length);
    if (atom == JS_ATOM_NULL) return -1;
    int result = JS_DefinePropertyValue(ctx, obj, atom, JS_DupValue(ctx, value), JS_PROP_C_W_E | JS_PROP_THROW);
    JS_FreeAtom(ctx, atom);
    return result;
}

int rjs_keys(JSContext *ctx, JSValueConst obj, JSPropertyEnum **table, uint32_t *count) {
    return JS_GetOwnPropertyNames(ctx, table, count, obj, JS_GPN_STRING_MASK | JS_GPN_ENUM_ONLY);
}
