#include "CRuneVoice.h"
#include <stdatomic.h>
#include <stdlib.h>

struct RuneWindowCursor {
    _Atomic(uint64_t) packed;
    _Atomic(uint64_t) generation;
    _Atomic(int) pending;
};

RuneWindowCursor *rune_window_cursor_new(void) {
    RuneWindowCursor *cursor = malloc(sizeof(*cursor));
    if (!cursor) return NULL;
    atomic_init(&cursor->packed, 0);
    atomic_init(&cursor->generation, 1);
    atomic_init(&cursor->pending, 0);
    return cursor;
}

void rune_window_cursor_dispose(RuneWindowCursor *cursor) { free(cursor); }

int rune_window_cursor_publish(RuneWindowCursor *cursor, uint64_t frame, int reverse) {
    const uint64_t direction = UINT64_C(1) << 63;
    const uint64_t position = frame < direction ? frame : direction - 1;
    const uint64_t packed = position | (reverse ? direction : 0);
    if (atomic_exchange_explicit(&cursor->packed, packed, memory_order_acq_rel) == packed) return 0;
    atomic_fetch_add_explicit(&cursor->generation, 1, memory_order_release);
    return !atomic_exchange_explicit(&cursor->pending, 1, memory_order_seq_cst);
}

void rune_window_cursor_acknowledge(RuneWindowCursor *cursor) {
    atomic_exchange_explicit(&cursor->pending, 0, memory_order_seq_cst);
}

uint64_t rune_window_cursor_generation(const RuneWindowCursor *cursor) {
    return atomic_load_explicit(&cursor->generation, memory_order_acquire);
}

uint64_t rune_window_cursor_position(const RuneWindowCursor *cursor) {
    return atomic_load_explicit(&cursor->packed, memory_order_acquire);
}
