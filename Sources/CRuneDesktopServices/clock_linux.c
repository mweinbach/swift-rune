#if defined(__linux__) && !defined(__ANDROID__)
// Emit the same timer helpers for clients compiling without POSIX declarations.
#ifndef _POSIX_C_SOURCE
#define _POSIX_C_SOURCE 200809L
#endif
#define RUNE_CLOCK_IMPLEMENTATION
#include "RuneClock.h"
#endif
