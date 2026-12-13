#ifndef RUNE_ANDROID_SEMANTICS_H
#define RUNE_ANDROID_SEMANTICS_H
#include <stdint.h>

typedef struct RuneAndroidSemantics RuneAndroidSemantics;
typedef int32_t (*RuneAndroidSemanticAction)(void *context, const char *operation,
    int32_t node, const uint8_t *json, int32_t length);

// All calls are made on the NativeActivity main looper.
RuneAndroidSemantics *rune_android_semantics_open(void *activity, void *context, RuneAndroidSemanticAction action);
void rune_android_semantics_close(RuneAndroidSemantics *bridge);
int32_t rune_android_semantics_reader(RuneAndroidSemantics *bridge);
typedef void (*RuneAndroidRestoredState)(void *context, const uint8_t *bytes, int32_t count);
void rune_android_take_saved_state(void *activity, void *context, RuneAndroidRestoredState receive);
int32_t rune_android_publish_saved_state(RuneAndroidSemantics *bridge, const uint8_t *bytes, int32_t count);
void rune_android_semantics_publish(RuneAndroidSemantics *bridge, int32_t tree, const uint8_t *json, int32_t length);
void rune_android_prepare_services(void *activity);
int32_t rune_android_semantics_options(RuneAndroidSemantics *bridge, int32_t flags);
float rune_android_semantics_display_hz(RuneAndroidSemantics *bridge);
int32_t rune_android_semantics_haptic(RuneAndroidSemantics *bridge, int32_t constant);
int32_t rune_android_document_start(RuneAndroidSemantics *bridge, uint64_t id, const uint8_t *json, int32_t length);
// Document handles may be opened on background threads after UI teardown.
int32_t rune_android_documents_init(void *vm, void *context);
int32_t rune_android_documents_open(const char *uri, const char *mode);
// Credential operations are read=0, write=1, delete=2, clearService=3 and list=4.
// Free even empty results via rune_android_credential_clear, which wipes secret bytes.
typedef struct { char *tag; uint8_t *bytes; int32_t count; } RuneAndroidCredentialResult;
void rune_android_credentials_init(void *vm, void *context);
void rune_android_credential_clear(RuneAndroidCredentialResult *out);
int32_t rune_android_credential_request(int32_t op, const char *key, const char *replace_prefix,
                                       const uint8_t *aad, int32_t aad_len,
                                       const uint8_t *secret, int32_t secret_len,
                                       RuneAndroidCredentialResult *out);
// One-shot sentence checks. A delivery with id zero invalidates the old
// session. Count -1 drops an individual request that could not be dispatched.
typedef void (*RuneAndroidSpellDelivery)(uint64_t id, const int32_t *fields, int32_t count,
                                          const uint16_t *suggestions, int32_t units);
void rune_android_spell_init(void *vm, void *context);
int32_t rune_android_spell_check(uint64_t id, const uint8_t *text, int32_t count, int32_t limit,
                                  RuneAndroidSpellDelivery delivery);
// The checked entry point returns 0 after launch, or a presence status on failure.
// JNI exceptions carry a caller-owned UTF-16 message, released by rune_android_prompt_error_clear.
typedef struct { uint16_t *message; int32_t length; } RuneAndroidPromptError;
int32_t rune_android_presence_submit(RuneAndroidSemantics *bridge, uint64_t id,
    const uint8_t *json, int32_t length, RuneAndroidPromptError *error);
void rune_android_prompt_error_clear(RuneAndroidPromptError *error);
int32_t rune_android_presence_start(RuneAndroidSemantics *bridge, uint64_t id, const uint8_t *json, int32_t length);
#endif
