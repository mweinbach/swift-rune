#pragma once
#include <stddef.h>
#include <stdint.h>

typedef struct RuneSecretSession RuneSecretSession;

// The session owns each reply. Swift copies the requested fields before
// making the next call or closing the session. Paths are NUL terminated.
typedef struct {
    int failed;
    int denied;
    char *remote_error;
    char *path;
    char *prompt;
    char **paths;
    char **locked;
    uint64_t modified;
    const uint8_t *bytes;
    size_t length;
} RuneSecretReply;

RuneSecretSession *rune_secret_session_new(void);
const RuneSecretReply *rune_secret_open(RuneSecretSession *session);
void rune_secret_close(RuneSecretSession *session);
const RuneSecretReply *rune_secret_search(RuneSecretSession *, const char *service, const char *account);
const RuneSecretReply *rune_secret_unlock(RuneSecretSession *, const char *const *paths);
const RuneSecretReply *rune_secret_alias(RuneSecretSession *, const char *alias);
const RuneSecretReply *rune_secret_collection(RuneSecretSession *, const char *label, const char *alias);
const RuneSecretReply *rune_secret_create(RuneSecretSession *, const char *collection, const char *service,
                                          const char *account, const char *label, const uint8_t *bytes, size_t count);
const RuneSecretReply *rune_secret_modified(RuneSecretSession *, const char *item);
const RuneSecretReply *rune_secret_account(RuneSecretSession *, const char *item);
const RuneSecretReply *rune_secret_get(RuneSecretSession *, const char *item);
const RuneSecretReply *rune_secret_delete(RuneSecretSession *, const char *item);

typedef enum {
    RUNE_SECRET_PROMPT_UNLOCK,
    RUNE_SECRET_PROMPT_PATH,
    RUNE_SECRET_PROMPT_DELETE
} RuneSecretPrompt;
const RuneSecretReply *rune_secret_prompt(RuneSecretSession *, const char *path, RuneSecretPrompt result);
