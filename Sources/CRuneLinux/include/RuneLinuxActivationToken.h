#pragma once
#include <stdint.h>

/* Non-blocking Wayland xdg_activation_token_v1 requests sourced from a Rune SDL window's
   wl_surface (upstream open_url/wayland.rs + platform/activation.rs, 7515dc393). */
typedef struct RuneLinuxActivationToken RuneLinuxActivationToken;

/* 1 when the SDL window `window_id` is a Wayland surface, else 0. */
int rune_linux_activation_token_supported(uint32_t window_id);
/* Read the latest button or key transition or touch-down on this display. */
int rune_linux_activation_input(uint32_t window_id, uint32_t *seat, uint32_t *serial, uint32_t *surface);
/* Focus requires the same live seat and serial. Use the source window here. */
RuneLinuxActivationToken *rune_linux_activation_begin(uint32_t window_id, uint32_t seat, uint32_t serial,
                                                       const char *app_id);
/* Send to the target surface. 1 sent, 0 still binding, -1 unavailable or failed. */
int rune_linux_activation_send(uint32_t window_id, const char *token);
/* External links may request without input. A live serial uses its source
   surface when available. No registry or token roundtrip blocks SDL. */
RuneLinuxActivationToken *rune_linux_activation_token_request(uint32_t window_id, const char *app_id);
/* Dispatches already-read events without blocking. Returns 1 once `done` arrived (the token is
   stored in *token and released with rune_linux_activation_token_free_string), 0 while pending,
   or -1 when the display failed. */
int rune_linux_activation_token_poll(RuneLinuxActivationToken *request, char **token);
void rune_linux_activation_token_free_string(char *token);
/* Destroys the token proxy (answered or not) and its private queue. */
void rune_linux_activation_token_destroy(RuneLinuxActivationToken *request);
