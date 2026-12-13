// Rune loads the dictionary engine and the two dictionary files on first use.
import { fetchRuneGuest } from './rune-web-guest.mjs';
import { DEFAULT_FETCH_TIMEOUT_MS } from './rune-web-fetch.mjs';

const bundledURL = new URL('../spell.wasm', import.meta.url);
const legacyURL = new URL('./rune-spellbook.wasm', import.meta.url);
const maximumBytes = 4 * 1024 * 1024;
const required = ['alloc', 'dealloc', 'out_ptr', 'load_dict', 'free_dict', 'check_word', 'suggest', 'add_word'];
const utf8 = new TextEncoder();
const decode = new TextDecoder('utf-8', { fatal: true, ignoreBOM: true });
let bundledEngine;

export function validateSpellHeader(bytes) {
    return bytes.byteLength >= 8 && bytes.byteLength <= maximumBytes &&
        bytes[0] === 0 && bytes[1] === 0x61 && bytes[2] === 0x73 && bytes[3] === 0x6d;
}

export function validateSpellModule(module) {
    const names = new Map(WebAssembly.Module.exports(module).map(e => [e.name, e.kind]));
    return !WebAssembly.Module.imports(module).length && names.get('memory') === 'memory' &&
        required.every(name => names.get(name) === 'function');
}

async function download(url, signal) {
    const controller = new AbortController();
    const cancel = () => controller.abort(signal.reason);
    signal?.throwIfAborted();
    signal?.addEventListener('abort', cancel, {once: true});
    const timeout = setTimeout(() => controller.abort(), DEFAULT_FETCH_TIMEOUT_MS);
    try {
        const module = await fetchRuneGuest(url, controller.signal, maximumBytes, validateSpellHeader, validateSpellModule);
        controller.signal.throwIfAborted();
        return module;
    } finally {
        clearTimeout(timeout);
        signal?.removeEventListener('abort', cancel);
    }
}

// rune-spell/src/wire.rs. Reject the whole response on malformed lengths or UTF-8.
export function decodeSpellSuggestions(bytes) {
    if (!bytes.byteLength) return [];
    if (bytes.byteLength > 32768) throw new RangeError('Oversized suggestion response');
    const data = new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength);
    const count = data.getUint32(0, true);
    if (count > 64) throw new RangeError('Too many suggestions');
    let offset = 4;
    const words = [];
    for (let i = 0; i < count; ++i) {
        const length = data.getUint32(offset, true);
        offset += 4;
        if (length > 256 || length > data.byteLength - offset) throw new RangeError('Invalid suggestion length');
        words.push(decode.decode(bytes.subarray(offset, offset + length)));
        offset += length;
    }
    if (offset !== bytes.byteLength) throw new RangeError('Trailing suggestion bytes');
    return words;
}

function dictionaryBytes(value) {
    if (typeof value === 'string') return utf8.encode(value);
    if (value instanceof Uint8Array) return value;
    throw new TypeError('Expected dictionary text or UTF-8 bytes');
}

async function openEngine(module, signal) {
    if (!validateSpellModule(module)) throw new TypeError('Unsupported spelling module');
    const { exports: api } = await WebAssembly.instantiate(module);
    // A separately hosted upstream guest has no Swift-specific prose exports.
    // Use the bundled tokenizer for it, preserving UTF-8 spans and word breaks.
    let prose = api;
    if (!api.spell_buffer || !api.spell_prose || !api.spell_prose_length) {
        const tokenizer = await download(legacyURL, signal);
        prose = (await WebAssembly.instantiate(tokenizer)).exports;
    }
    const dictionaries = typeof FinalizationRegistry === 'function'
        ? new FinalizationRegistry(id => api.free_dict(id)) : null;

    function staged(bytes, body) {
        const length = bytes.byteLength;
        if (!length || length > 64 * 1024 * 1024) throw new RangeError('Invalid UTF-8 input length');
        const pointer = api.alloc(length) >>> 0;
        if (!pointer) throw new RangeError('Unable to allocate Spellbook input');
        try {
            new Uint8Array(api.memory.buffer, pointer, length).set(bytes);
            return body(pointer, length);
        } finally {
            api.dealloc(pointer, length);
        }
    }

    return {
        // Share the compiled code, never a dictionary handle or mutable memory.
        module,
        proseRanges(text) {
            const bytes = dictionaryBytes(text);
            if (!bytes.length) return new Uint32Array();
            const start = prose.spell_buffer(bytes.length) >>> 0;
            if (!start) throw new RangeError('Unable to allocate spelling input');
            new Uint8Array(prose.memory.buffer, start, bytes.length).set(bytes);
            const pointer = prose.spell_prose() >>> 0;
            return new Uint32Array(prose.memory.buffer, pointer, prose.spell_prose_length() >>> 0).slice();
        },
        dictionary(aff, dic) {
            const rules = dictionaryBytes(aff), entries = dictionaryBytes(dic);
            let id = staged(rules, (ap, al) => staged(entries, (dp, dl) => api.load_dict(ap, al, dp, dl)));
            if (id < 0) throw new Error('Invalid UTF-8 Hunspell dictionary or dictionary limit reached');

            function wordCall(word, max, fallback, call) {
                if (id < 0) throw new Error('Dictionary was released');
                if (typeof word !== 'string') throw new TypeError('Expected a word');
                const bytes = utf8.encode(word);
                if (!bytes.length || bytes.length > max) return fallback;
                return staged(bytes, (p, n) => call(id, p, n));
            }
            const dictionary = {
                check(word) {
                    return wordCall(word, 512, true, (i, p, n) => api.check_word(i, p, n) !== 0);
                },
                add(word) {
                    return wordCall(word, 256, false, (i, p, n) => api.add_word(i, p, n) === 1);
                },
                suggest(word) {
                    return wordCall(word, 512, [], (i, p, n) => {
                        const size = api.suggest(i, p, n, 64) >>> 0;
                        if (!size) return [];
                        const ptr = api.out_ptr() >>> 0;
                        return decodeSpellSuggestions(new Uint8Array(api.memory.buffer, ptr, size));
                    });
                },
                free() {
                    dictionaries?.unregister(dictionary);
                    if (id >= 0) api.free_dict(id);
                    id = -1;
                },
            };
            dictionaries?.register(dictionary, id, dictionary);
            return dictionary;
        },
    };
}

export async function loadSpellbookURL(url, signal) {
    return openEngine(await download(url, signal), signal);
}

// Hosts serving only the SwiftPM Web resource directory have no parent asset.
// Only retry a missing default asset. Reject malformed or untrusted guests.
async function loadBundled() {
    let module;
    try {
        module = await download(bundledURL);
    } catch (error) {
        if (error.status !== 404 && error.status !== 410) throw error;
        module = await download(legacyURL);
    }
    return openEngine(module);
}

/** Load the shared browser engine, or make an isolated instance from Wasm bytes/a compiled module. */
export async function loadSpellbook(source) {
    if (source instanceof WebAssembly.Module) return openEngine(source);
    if (source !== undefined) {
        const bytes = ArrayBuffer.isView(source)
            ? new Uint8Array(source.buffer, source.byteOffset, source.byteLength) : new Uint8Array(source);
        if (!validateSpellHeader(bytes)) throw new TypeError('Invalid spelling module');
        return openEngine(await WebAssembly.compile(bytes));
    }
    return bundledEngine ??= loadBundled().catch(error => {
        bundledEngine = undefined;
        throw error;
    });
}
