#pragma once
#include <EGL/egl.h>

// Track EGL users of Rune's own SDL video connection only. An externally
// owned SDL display, or any connection passed to the embedding API, is
// never terminated by the desktop window host.
void rune_linux_video_egl(EGLDisplay display);
