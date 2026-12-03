// Pure formatting helpers for the browser file picker bridge (`platform/web/bridge.js`,
// upstream 658d9af5b): MIME patterns (`image/*`, `image/png`) pass through to
// `<input type="file" accept>` and `showSaveFilePicker` `types` unprefixed, plain extensions
// become `.ext`, and wildcards / malformed slash entries are skipped.

const MIME_PATTERN_RE = /^[a-z0-9!#$%&'+.^_`|~-]+\/(?:\*|[a-z0-9!#$%&'+.^_`|~-]+)$/i;

/// Classifies one filter entry as `{ kind: 'mime' | 'ext', value }`, or `null` when it is a
/// wildcard or malformed.
export function parsePickerFilterEntry(raw) {
    const trimmed = String(raw ?? '').trim();
    if (!trimmed || trimmed === '*' || trimmed === '*.*' || trimmed === '*/*') return null;
    if (trimmed.includes('/')) {
        return MIME_PATTERN_RE.test(trimmed) ? { kind: 'mime', value: trimmed.toLowerCase() } : null;
    }
    const ext = trimmed.replace(/^[* .]+/, '').trim();
    return ext && ext !== '*' ? { kind: 'ext', value: `.${ext}` } : null;
}

/// The `accept` attribute for `<input type="file">`: deduplicated MIME patterns and `.ext` tokens.
export function formatPickerAccept(filters) {
    const tokens = [];
    for (const f of filters ?? []) {
        for (const raw of f?.extensions ?? []) {
            const parsed = parsePickerFilterEntry(raw);
            if (parsed) tokens.push(parsed.value);
        }
    }
    return [...new Set(tokens)].join(',');
}

/// `showSaveFilePicker` `types`: MIME keys carry the filter's extensions on the first key;
/// extension-only filters fall back to `application/octet-stream`.
export function formatFsaTypes(filters) {
    const out = [];
    for (const f of filters ?? []) {
        const mimes = [];
        const exts = [];
        for (const raw of f?.extensions ?? []) {
            const parsed = parsePickerFilterEntry(raw);
            if (!parsed) continue;
            if (parsed.kind === 'mime') mimes.push(parsed.value);
            else exts.push(parsed.value);
        }
        const uniqueMimes = [...new Set(mimes)];
        const uniqueExts = [...new Set(exts)];
        if (!uniqueMimes.length && !uniqueExts.length) continue;
        const accept = {};
        if (uniqueMimes.length) {
            uniqueMimes.forEach((mime, i) => {
                accept[mime] = i === 0 ? uniqueExts : [];
            });
        } else {
            accept['application/octet-stream'] = uniqueExts;
        }
        const description = String(f?.name ?? '').trim() || [...uniqueMimes, ...uniqueExts].join(', ');
        out.push({ description, accept });
    }
    return out;
}

/// The hidden `<input type="file">`'s `aria-label`: the dialog title, else a default.
export function pickerAriaLabel(title, multiple) {
    return String(title ?? '').trim() || (multiple ? 'Choose files' : 'Choose file');
}

/// Normalizes the `rune_web_file_dialog` payload, which is a JSON array of requests (or, from
/// older hosts, one request object), into a list.
export function pickerRequests(payload) {
    if (Array.isArray(payload)) return payload.filter(req => req && typeof req === 'object');
    return payload && typeof payload === 'object' ? [payload] : [];
}
