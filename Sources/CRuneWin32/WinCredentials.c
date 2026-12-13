#ifdef _WIN32
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <wincred.h>
#include "RuneWinCredentials.h"

uint32_t rune_win_credential_write(const uint16_t *target, const uint16_t *account,
                                   const uint8_t *bytes, uint32_t length) {
    CREDENTIALW credential = {0};
    credential.Type = CRED_TYPE_GENERIC;
    credential.TargetName = (LPWSTR)target;
    credential.UserName = (LPWSTR)account;
    credential.Persist = CRED_PERSIST_LOCAL_MACHINE;
    credential.CredentialBlobSize = length;
    credential.CredentialBlob = length ? (LPBYTE)bytes : NULL;
    return CredWriteW(&credential, 0) ? ERROR_SUCCESS : GetLastError();
}

uint32_t rune_win_credential_read(const uint16_t *target, RuneWinCredential *out) {
    PCREDENTIALW entry = NULL;
    *out = (RuneWinCredential){0};
    if (!CredReadW((LPCWSTR)target, CRED_TYPE_GENERIC, 0, &entry)) return GetLastError();
    if (!entry) return ERROR_NOT_FOUND;
    out->allocation = entry;
    out->account = (const uint16_t *)entry->UserName;
    out->bytes = entry->CredentialBlob;
    out->length = entry->CredentialBlob ? entry->CredentialBlobSize : 0;
    return ERROR_SUCCESS;
}

void rune_win_credential_release(RuneWinCredential *entry) {
    PCREDENTIALW allocation = entry->allocation;
    if (!allocation) return;
    if (allocation->CredentialBlob)
        SecureZeroMemory(allocation->CredentialBlob, allocation->CredentialBlobSize);
    CredFree(allocation);
    *entry = (RuneWinCredential){0};
}

uint32_t rune_win_credential_delete(const uint16_t *target) {
    return CredDeleteW((LPCWSTR)target, CRED_TYPE_GENERIC, 0) ? ERROR_SUCCESS : GetLastError();
}
#endif
