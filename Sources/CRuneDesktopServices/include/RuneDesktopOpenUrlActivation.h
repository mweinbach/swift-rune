#ifndef RUNE_DESKTOP_OPEN_URL_ACTIVATION_H
#define RUNE_DESKTOP_OPEN_URL_ACTIVATION_H

#ifdef __cplusplus
extern "C" {
#endif

/* Launches the default handler for `url` with `XDG_ACTIVATION_TOKEN` set only on the child
   environment when `token` is non-empty (dropping a stale DESKTOP_STARTUP_ID), and stripping any
   inherited activation token otherwise (upstream open_url/wayland.rs, 7515dc393). Returns 1 when
   a handler was launched. Linux only; elsewhere returns 0. */
int rune_desktop_open_url_with_token(const char *url, const char *token);

#ifdef __cplusplus
}
#endif
#endif
