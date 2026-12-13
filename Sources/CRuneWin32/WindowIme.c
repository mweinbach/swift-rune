#ifdef _WIN32
#include "WindowIme.h"
#include <imm.h>
#include <math.h>
#include <stdlib.h>
#include <string.h>

void rune_ime_reset(RuneWinIme *ime) {
    free(ime->text);
    ime->text = NULL;
    ime->length = 0;
    ime->confirmed = FALSE;
    ime->composing = FALSE;
    ime->ended = FALSE;
    ime->lists = 0;
    ime->hasArea = ime->placed = FALSE;
    ime->source = NULL;
}

void rune_ime_document(RuneWinIme *ime, const uint16_t *text, uint32_t length,
                       uint32_t feed, uint32_t word, uint32_t count) {
    if (!ime->enabled || !text || length > (UINT32_MAX - sizeof(RECONVERTSTRING)) / 2 - 1 ||
        feed > length || word > length || count > length - word) {
        free(ime->text);
        ime->text = NULL;
        ime->length = 0;
        ime->confirmed = FALSE;
        return;
    }
    if (ime->text && ime->length == length && ime->feed == feed && ime->word == word &&
        ime->count == count && !memcmp(ime->text, text, (size_t)length * 2)) return;
    ime->confirmed = FALSE;
    free(ime->text);
    ime->text = malloc(((size_t)length + 1) * 2);
    if (!ime->text) { ime->length = 0; return; }
    memcpy(ime->text, text, (size_t)length * 2);
    ime->text[length] = 0;
    ime->length = length;
    ime->feed = feed;
    ime->word = word;
    ime->count = count;
}

static LONG bounded(double x) {
    return x > INT32_MAX ? INT32_MAX : x < INT32_MIN ? INT32_MIN : (LONG)round(x);
}

// Candidate lists and IMR_QUERYCHARPOSITION must agree even if the window
// moved to a different DPI since the last frame. Popup editors share the
// parent's IMC and report their caret in the popup's client coordinates.
static BOOL physical_area(const RuneWinIme *ime, HWND hwnd, RECT *area, LONG *height) {
    if (!ime->hasArea || !ime->source) return FALSE;
    const UINT dpi = GetDpiForWindow(ime->source);
    const double scale = dpi ? dpi / 96.0 : ime->scale;
    POINT origin = {0};
    if (ime->source != hwnd && (!ClientToScreen(ime->source, &origin) || !ScreenToClient(hwnd, &origin)))
        return FALSE;
    area->left = bounded((double)origin.x + bounded(ime->area[0] * scale));
    area->top = bounded((double)origin.y + bounded(ime->area[1] * scale));
    LONG width = bounded(fmax(0, ime->area[2]) * scale);
    *height = bounded(fmax(0, ime->area[3]) * scale);
    area->right = bounded((double)area->left + width);
    area->bottom = bounded((double)area->top + *height);
    return TRUE;
}

static void place(RuneWinIme *ime, HWND hwnd, BOOL refresh) {
    RECT area;
    LONG height;
    if (ime->positioning || !physical_area(ime, hwnd, &area, &height)) return;
    if (!refresh && ime->placed && EqualRect(&ime->last, &area)) return;
    HIMC imc = ImmGetContext(hwnd);
    if (!imc) return;
    ime->positioning = TRUE;
    POINT anchor = {area.left, area.bottom};
    BOOL ok = TRUE;
    if (!refresh) {
        COMPOSITIONFORM composition = {.dwStyle = CFS_POINT, .ptCurrentPos = anchor, .rcArea = area};
        ok = ImmSetCompositionWindow(imc, &composition);
    }
    DWORD lists = ime->lists | 1;
    for (DWORD i = 0; i < 4; ++i) {
        if (!(lists & (1u << i))) continue;
        CANDIDATEFORM form = {.dwIndex = i, .dwStyle = CFS_EXCLUDE, .ptCurrentPos = anchor, .rcArea = area};
        if (!ImmSetCandidateWindow(imc, &form)) ok = FALSE;
    }
    ImmReleaseContext(hwnd, imc);
    ime->positioning = FALSE;
    if (!refresh || !ok) {
        ime->placed = ok;
        ime->last = area;
    }
}

void rune_ime_area(RuneWinIme *ime, HWND hwnd, HWND source, const float *area, double scale) {
    if (!ime->enabled || !source || !area || !isfinite(area[0]) || !isfinite(area[1]) ||
        !isfinite(area[2]) || !isfinite(area[3])) {
        ime->hasArea = ime->placed = FALSE;
        return;
    }
    ime->source = source;
    ime->scale = isfinite(scale) && scale > 0 ? scale : 1;
    memcpy(ime->area, area, sizeof(ime->area));
    ime->hasArea = TRUE;
    place(ime, hwnd, FALSE);
}

void rune_ime_notify(RuneWinIme *ime, HWND hwnd, WPARAM command, LPARAM data) {
    if (!ime->enabled) return;
    DWORD bits = (DWORD)data & 15;
    switch (command) {
    case IMN_CHANGECANDIDATE: case IMN_OPENCANDIDATE:
        ime->lists |= bits;
        place(ime, hwnd, TRUE);
        break;
    case IMN_CLOSECANDIDATE: ime->lists &= ~bits; break;
    }
}

static LONG clamped(LONG x, LONG a, LONG b) {
    return x < a ? a : (x > b ? b : x);
}

BOOL rune_ime_request(RuneWinIme *ime, HWND hwnd, WPARAM request, LPARAM data, LRESULT *result) {
    if (!ime->enabled) return FALSE;
    *result = 0;
    if (request == IMR_QUERYCHARPOSITION) {
        if (!ime->hasArea) return FALSE;
        IMECHARPOSITION *pos = (IMECHARPOSITION *)data;
        if (!pos || (uintptr_t)pos % _Alignof(IMECHARPOSITION) || pos->dwSize < sizeof(*pos)) return TRUE;
        RECT area, client;
        LONG height;
        POINT origin = {0};
        if (!GetClientRect(hwnd, &client) || !ClientToScreen(hwnd, &origin) ||
            !physical_area(ime, hwnd, &area, &height)) return TRUE;
        LONG l = min(client.left, client.right), t = min(client.top, client.bottom);
        LONG r = max(client.left, client.right), b = max(client.top, client.bottom);
        if (l == r || t == b) return TRUE;
        pos->pt.x = bounded((double)origin.x + clamped(area.left, l, r));
        pos->pt.y = bounded((double)origin.y + clamped(area.top, t, b));
        pos->cLineHeight = max(1, height);
        pos->rcDocument = (RECT){bounded((double)origin.x + l), bounded((double)origin.y + t),
                                 bounded((double)origin.x + r), bounded((double)origin.y + b)};
        *result = 1;
        return TRUE;
    }
    if (!ime->text) return FALSE;
    RECONVERTSTRING *rs = (RECONVERTSTRING *)data;
    if (request == IMR_CONFIRMRECONVERTSTRING) {
        ime->confirmed = FALSE;
        if (!rs || (uintptr_t)rs % _Alignof(RECONVERTSTRING) || rs->dwSize < sizeof(*rs)) return TRUE;
        DWORD offset = rs->dwCompStrOffset;
        if ((offset & 1) || offset / 2 > ime->length || rs->dwCompStrLen > ime->length - offset / 2) return TRUE;
        ime->confirmed = TRUE;
        ime->offsetBytes = offset;
        ime->lengthUnits = rs->dwCompStrLen;
        *result = 1;
        return TRUE;
    }
    if (request != IMR_RECONVERTSTRING && request != IMR_DOCUMENTFEED) return FALSE;
    DWORD size = (DWORD)sizeof(*rs) + (ime->length + 1) * 2;
    if (rs) {
        if ((uintptr_t)rs % _Alignof(RECONVERTSTRING) || rs->dwSize < size) return TRUE;
        DWORD offset = (request == IMR_DOCUMENTFEED ? ime->feed : ime->word) * 2;
        DWORD length = request == IMR_DOCUMENTFEED ? 0 : ime->count;
        *rs = (RECONVERTSTRING){size, 0, ime->length, sizeof(*rs), length, offset, length, offset};
        memcpy(rs + 1, ime->text, (ime->length + 1) * 2);
    }
    *result = size;
    return TRUE;
}

static void *composition_data(HIMC imc, DWORD kind, LONG *length) {
    *length = ImmGetCompositionStringW(imc, kind, NULL, 0);
    if (*length <= 0) return NULL;
    void *bytes = malloc((size_t)*length);
    LONG got = bytes ? ImmGetCompositionStringW(imc, kind, bytes, (DWORD)*length) : -1;
    if (got < 0 || got > *length) {
        free(bytes);
        *length = -1;
        return NULL;
    }
    *length = got;
    return bytes;
}

static void take_selection(RuneWinIme *ime, RuneWinImeData *data, LONG bytes) {
    if (!ime->confirmed || !bytes) return;
    data->confirmed = 1;
    data->offset_bytes = ime->offsetBytes;
    data->length_units = ime->lengthUnits;
    ime->confirmed = FALSE;
}

BOOL rune_ime_compose(RuneWinIme *ime, HWND hwnd, RuneWinWindow *window, RuneImeEmit emit, LPARAM flags) {
    if (!ime->enabled || ime->changing || ime->ended) return FALSE;
    if (flags == 0) {
        ime->composing = FALSE;
        return emit(window, (RuneWinEvent){.kind = RUNE_WIN_IME_PREEDIT, .x = -1}) != 0;
    }
    // An IME can update just the cursor, target attributes or boundaries.
    // Snapshot one coherent result and release the HIMC before entering Swift.
    const DWORD updates = GCS_COMPSTR | GCS_CURSORPOS | GCS_COMPATTR | GCS_COMPCLAUSE;
    if (!(flags & (updates | GCS_RESULTSTR))) return FALSE;
    HIMC imc = ImmGetContext(hwnd);
    if (!imc) return FALSE;
    LONG resultBytes = -1, preeditBytes = -1, attrBytes = -1, clauseBytes = -1, cursor = -1;
    uint16_t *result = NULL, *text = NULL;
    uint32_t *clauses = NULL;
    uint8_t *attributes = NULL;
    if (flags & GCS_RESULTSTR) result = composition_data(imc, GCS_RESULTSTR, &resultBytes);
    if (flags & updates) {
        text = composition_data(imc, GCS_COMPSTR, &preeditBytes);
        attributes = composition_data(imc, GCS_COMPATTR, &attrBytes);
        clauses = composition_data(imc, GCS_COMPCLAUSE, &clauseBytes);
        cursor = ImmGetCompositionStringW(imc, GCS_CURSORPOS, NULL, 0);
    }
    ImmReleaseContext(hwnd, imc);
    BOOL redraw = FALSE;
    BOOL committed = resultBytes >= 0 && !(resultBytes & 1);
    uint64_t owner = ime->owner;
    if (committed) {
        RuneWinImeData data = {0};
        ime->composing = FALSE;
        if (emit(window, (RuneWinEvent){.kind = RUNE_WIN_IME_PREEDIT, .x = -1})) redraw = TRUE;
        if (ime->enabled && ime->owner == owner) {
            take_selection(ime, &data, resultBytes);
            if (emit(window, (RuneWinEvent){.kind = RUNE_WIN_IME_COMMIT, .text = result, .ime = &data,
                                            .length = (uint32_t)resultBytes / 2})) redraw = TRUE;
        }
    }
    if (ime->enabled && ime->owner == owner && preeditBytes >= 0 && !(preeditBytes & 1) &&
        (preeditBytes || (!committed && (flags & GCS_COMPSTR)))) {
        RuneWinImeData data = {
            .clauses = clauses, .clause_count = clauseBytes > 0 ? (uint32_t)clauseBytes / 4 : 0,
            .attributes = attributes, .attribute_count = attrBytes > 0 ? (uint32_t)attrBytes : 0
        };
        take_selection(ime, &data, preeditBytes);
        ime->composing = preeditBytes > 0;
        if (emit(window, (RuneWinEvent){.kind = RUNE_WIN_IME_PREEDIT, .text = text, .ime = &data,
                                        .length = (uint32_t)preeditBytes / 2, .x = cursor})) redraw = TRUE;
    }
    free(attributes);
    free(clauses);
    free(text);
    free(result);
    return redraw;
}
#endif
