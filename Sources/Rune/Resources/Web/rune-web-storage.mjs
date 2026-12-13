// Synchronous, per-reactor localStorage access plus asynchronous StorageManager requests.
const encode = new TextEncoder();
const decode = new TextDecoder('utf-8', { ignoreBOM: true });

function exception(error) {
    let name, message, code;
    try { name = typeof error?.name === 'string' ? error.name.trim() : ''; } catch {}
    try { message = typeof error?.message === 'string' ? error.message : ''; } catch {}
    try { if (Number.isFinite(error?.code) && error.code >= 0) code = Math.trunc(error.code); } catch {}
    const detail = name && message ? name + ': ' + message :
        name || message || (typeof error === 'string' ? error : 'storage operation failed');
    if (name === 'QuotaExceededError' || name === 'NS_ERROR_DOM_QUOTA_REACHED') return [-2, detail];
    if (name === 'SecurityError') return [-3, detail];
    if (code === 22 || code === 1014) return [-2, detail];
    if (code === 18) return [-3, detail];
    // Classify remaining message-only hints once, in the shared Swift path.
    return [-1, detail];
}

export function createRuneStorageImports(getMemory, complete, host = globalThis) {
    let pending;
    const text = (p, n) => decode.decode(new Uint8Array(getMemory().buffer, p >>> 0, n >>> 0));
    return {
        storageOp(op, key, keyLength, value, valueLength, size) {
            let status = 0, result;
            try {
                const storage = host?.localStorage;
                if (!storage) throw 'no localStorage';
                const k = text(key, keyLength);
                if (op === 0) {
                    result = storage.getItem(k);
                    if (result != null) status = 1;
                } else if (op === 1) {
                    storage.setItem(k, text(value, valueLength));
                } else if (op === 2) storage.removeItem(k);
                else throw 'invalid storage operation';
            } catch (error) {
                [status, result] = exception(error);
            }
            pending = status ? encode.encode(result) : undefined;
            new DataView(getMemory().buffer).setUint32(size >>> 0, pending?.length ?? 0, true);
            return status;
        },
        storageRead(ptr, length) {
            const bytes = pending;
            pending = undefined;
            if (!bytes || bytes.length !== (length >>> 0)) return 0;
            new Uint8Array(getMemory().buffer, ptr >>> 0, bytes.length).set(bytes);
            return 1;
        },
        storageRequest(op, token) {
            if (typeof complete !== 'function') return 0;
            let promise;
            try {
                const storage = host?.navigator?.storage;
                const method = ['persist', 'persisted', 'estimate'][op];
                if (!method || typeof storage?.[method] !== 'function') return 0;
                // Call immediately to keep the user activation for persist().
                promise = storage[method]();
            } catch { return 0; }
            Promise.resolve(promise).then(result => {
                if (op !== 2) return [typeof result === 'boolean' ? Number(result) : -1, NaN, NaN];
                const count = n => Number.isFinite(n) && n >= 0 ? n : NaN;
                return [2, count(result?.usage), count(result?.quota)];
            }).catch(() => [-1, NaN, NaN]).then(values => complete(token, ...values));
            return 1;
        },
    };
}
