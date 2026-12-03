#pragma once
#include <stdint.h>

/* Non-blocking Wayland xdg_activation_token_v1 requests sourced from a Rune SDL window's
   wl_surface (upstream open_url/wayland.rs + platform/activation.rs, 7515dc393). */
typedef struct RuneLinuxActivationToken RuneLinuxActivationToken;

/* 1 when the SDL window `window_id` is a Wayland surface, else 0. */
int rune_linux_activation_token_supported(uint32_t window_id);
/* Commits a token request (optional app_id; no input serial) on a private queue and flushes
   without a roundtrip for the token. NULL when not Wayland, the compositor lacks
   xdg_activation_v1, or the flush hit a fatal connection error. */
RuneLinuxActivationToken *rune_linux_activation_token_request(uint32_t window_id, const char *app_id);
/* Dispatches already-read events without blocking. Returns 1 once `done` arrived (the token is
   stored in *token and released with rune_linux_activation_token_free_string), 0 while pending,
   or -1 when the display failed. */
int rune_linux_activation_token_poll(RuneLinuxActivationToken *request, char **token);
void rune_linux_activation_token_free_string(char *token);
/* Destroys the token proxy (answered or not) and its private queue. */
void rune_linux_activation_token_destroy(RuneLinuxActivationToken *request);
