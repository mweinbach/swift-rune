// Each reactor checks against its own chosen set of dictionaries. Only dictionary assets
// cross the network; the text, suggestions and learned words stay in the browser.
import { fetchBytes as fetchResource, DEFAULT_FETCH_TIMEOUT_MS } from './rune-web-fetch.mjs';

export { DEFAULT_FETCH_TIMEOUT_MS };
export const DEFAULT_MAX_FETCH_BYTES = 32 * 1024 * 1024;

// Dictionary downloads use the same bounded streaming and cancellation path
// as other web resources. Each of the .aff and .dic files has its own limit.
export async function fetchBytes(url, maxBytes, timeoutMs, signal) {
    const [, , bytes] = await fetchResource(
        url, maxBytes ?? DEFAULT_MAX_FETCH_BYTES, timeoutMs ?? DEFAULT_FETCH_TIMEOUT_MS, 0, signal
    );
    return bytes;
}

const reactors = new WeakMap();
const utf8 = new TextEncoder();
const decode = new TextDecoder('utf-8', {ignoreBOM: true});
const reasonableWordCache = 8192;
const maxBatch = 4096;
const maxPendingWords = 16_384;
const maxSuggestions = 512;
const maxLearned = 4096;

// Match the native token gate before fetching a dictionary or initializing WASM.
function hasCheckableWord(text) {
    return /\p{Alphabetic}[^\p{White_Space}\0]*\p{Alphabetic}/u.test(text);
}

function put(cache, key, value, limit = reasonableWordCache) {
    if (cache.size >= limit) cache.clear();
    cache.set(key, value);
    return value;
}

class BrowserSpelling {
    constructor(doc) {
        this.doc = doc;
        this.selected = [];
        this.generation = 0;
        this.entries = new Map();
        this.listeners = new Set();
        this.learned = new Set();
        this.ignored = new Set();
        this.words = new Map();
        this.lines = new Map();
        this.epoch = 0;
        this.traps = 0;
        this.worker = null;
        this.pending = new Map();
        this.suggestions = new Map();
        this.suggesting = new Set();
        this.engine = null;
        this.engineURL = 'spell.wasm';
        this.engineRequest = null;
        this.engineAbort = null;
    }

    setEngineURL(raw) {
        const url = raw.trim();
        if (!url || url === this.engineURL) return;
        this.engineURL = url;
        this.traps = 0;
        if (!this.engineRequest) return;
        const pending = [...this.entries.values()].some(entry => entry.pending);
        this.release();
        if (pending) this.ready();
        // The setter may run inside a Swift call. Notify after the reactor
        // returns so it cannot reenter a checker holding its cache lock.
        queueMicrotask(() => { for (const changed of this.listeners) changed(); });
    }

    loadEngine() {
        if (!this.engineRequest) {
            const url = this.engineURL;
            const {signal} = this.engineAbort = new AbortController();
            this.engineRequest = import('./rune-spellbook.mjs').then(async module => {
                const engine = url === 'spell.wasm' ? await module.loadSpellbook()
                    : await module.loadSpellbookURL(new URL(url, this.doc?.baseURI ?? globalThis.location.href), signal);
                if (!signal.aborted && typeof globalThis.Worker === 'function') {
                    // The bundled tokenizer stays synchronous. The worker receives
                    // the validated, zero-import module in a separate instance.
                    try {
                        const { openSpellWorker } = await import('./rune-web-spell-client.mjs');
                        const worker = await openSpellWorker(engine.module, signal, failed => this.trap(failed));
                        if (signal.aborted) worker?.close();
                        else this.worker = worker;
                    } catch {
                        // Restricted hosts can still use the local Spellbook guest.
                    }
                }
                return engine;
            });
        }
        return this.engineRequest;
    }

    changed() {
        this.generation = (this.generation + 1) | 0;
        this.lastText = null;
        this.lastRanges = null;
    }

    notify() {
        for (const changed of this.listeners) changed();
    }

    invalidate() {
        this.changed();
        ++this.epoch;
        this.words.clear();
        this.lines.clear();
        this.longLine = null;
        this.pending.clear();
        this.suggestions.clear();
        this.suggesting.clear();
        this.deferred = false;
    }

    trap(worker) {
        if (this.worker !== worker) return;
        ++this.traps;
        this.release();
        // A failed post can be reported from inside a synchronous Swift call.
        queueMicrotask(() => this.notify());
    }

    discard(entry) {
        entry.abort.abort();
        if (entry.dictionary == null) return;
        if (this.worker) this.worker.free(entry.dictionary).catch(() => {});
        else entry.dictionary.free();
    }

    select(tags) {
        if (this.selected.length === tags.length && this.selected.every((tag, i) => tag === tags[i])) return;
        for (const [tag, entry] of this.entries) {
            if (!tags.includes(tag)) {
                this.entries.delete(tag);
                this.discard(entry);
            }
        }
        this.selected = tags;
        this.invalidate();
    }

    async load(tag, entry) {
        try {
            const base = new URL('spell/', this.doc?.baseURI ?? globalThis.location.href);
            const source = async suffix => {
                const url = new URL(encodeURIComponent(tag) + suffix, base);
                return fetchBytes(url, DEFAULT_MAX_FETCH_BYTES, DEFAULT_FETCH_TIMEOUT_MS, entry.abort.signal);
            };
            // The optional engine and the two Hunspell files fetch concurrently on first use.
            const [engine, aff, dic] = await Promise.all([
                this.loadEngine(), source('.aff'), source('.dic')
            ]);
            if (this.entries.get(tag) !== entry) return;
            const worker = this.worker;
            if (worker) {
                const learned = [...this.learned];
                const id = await worker.load(aff, dic, learned);
                if (this.entries.get(tag) !== entry) {
                    if (this.worker === worker) worker.free(id).catch(() => {});
                    return;
                }
                // Queue the learned-word delta on the same FIFO before a
                // dictionary can be used by a subsequent check.
                if (this.learned.size > learned.length) {
                    let index = 0;
                    try {
                        // A Set iterator also sees words learned during an
                        // earlier add. A sliced snapshot could lose those.
                        for (const word of this.learned) {
                            if (index++ < learned.length) continue;
                            await worker.add([id], word);
                            if (this.entries.get(tag) !== entry) {
                                if (this.worker === worker) worker.free(id).catch(() => {});
                                return;
                            }
                        }
                    } catch (error) {
                        if (this.worker === worker) worker.free(id).catch(() => {});
                        throw error;
                    }
                }
                entry.dictionary = id;
            } else {
                entry.dictionary = engine.dictionary(aff, dic);
                for (const word of this.learned) entry.dictionary.add(word);
            }
            this.engine = engine;
        } catch (error) {
            if (this.entries.get(tag) !== entry) return;
            entry.abort.abort();
            console.warn('Rune spelling could not load ' + tag, error);
        }
        entry.pending = false;
        this.invalidate();
        this.notify();
    }

    ready() {
        // A deterministic guest fault gets at most two clean reloads.
        if (this.suspended || this.traps > 2) return [];
        let loading = false;
        const dictionaries = [];
        for (const tag of this.selected) {
            let entry = this.entries.get(tag);
            if (!entry) {
                entry = { pending: true, abort: new AbortController(), dictionary: null };
                this.entries.set(tag, entry);
                void this.load(tag, entry);
            }
            if (entry.pending) loading = true;
            else if (entry.dictionary != null) dictionaries.push(entry.dictionary);
        }
        return loading ? [] : dictionaries;
    }

    // Pending words share a single request across lines. Append offsets
    // directly to those lines when an answer arrives. A cursor lets large
    // paragraphs make progress even when the bounded word cache wraps.
    line(text, dictionaries, batch) {
        const previous = this.lines.get(text) ?? (this.longLine?.text === text ? this.longLine.result : null);
        if (previous?.done) return previous;
        const bytes = utf8.encode(text);
        const result = previous ?? { ranges: [], length: bytes.length, next: 0 };
        const candidates = this.engine.proseRanges(bytes);
        for (; result.next < candidates.length; result.next += 2) {
            const start = candidates[result.next], end = candidates[result.next + 1];
            if (end - start > 512) continue;
            const word = decode.decode(bytes.subarray(start, end));
            if (this.ignored.has(word) || this.learned.has(word)) continue;
            let correct = this.words.get(word);
            if (correct === undefined && this.worker) {
                let hits = this.pending.get(word);
                if (!hits) {
                    if (this.pending.size >= maxPendingWords) {
                        this.deferred = true;
                        break;
                    }
                    this.pending.set(word, hits = []);
                    batch.push(word);
                }
                hits.push(result, start, end);
                continue;
            }
            if (correct === undefined) {
                correct = dictionaries.some(dictionary => dictionary.check(word));
                put(this.words, word, correct);
            }
            if (!correct) result.ranges.push(start, end);
        }
        result.done = result.next === candidates.length;
        if (bytes.length <= 4096) put(this.lines, text, result);
        else this.longLine = { text, result };
        return result;
    }

    async checkBatch(ids, words) {
        const epoch = this.epoch;
        let reply;
        for (let retry = 0; retry <= 2; ++retry) {
            try {
                reply = await this.worker.check(ids, words);
                break;
            } catch {
                if (epoch !== this.epoch) return;
            }
        }
        if (epoch !== this.epoch) return;
        let wake = this.deferred, prefetch = 0;
        this.deferred = false;
        for (let i = 0; i < words.length; ++i) {
            const word = words[i], hits = this.pending.get(word);
            this.pending.delete(word);
            const status = reply?.statuses[i];
            if (status !== 0 && status !== 1) continue;
            put(this.words, word, status === 1, maxPendingWords);
            if (status !== 0) continue;
            for (let j = 0; j < hits.length; j += 3) {
                hits[j].ranges.push(hits[j + 1], hits[j + 2]);
                hits[j].unsorted = true;
            }
            wake = true;
            if (reply.suggestions.has(i)) {
                this.cacheSuggestions(word, reply.suggestions.get(i));
            } else if (prefetch++ < 16) {
                void this.requestSuggestions(ids, word);
            }
        }
        if (wake) {
            this.changed();
            this.notify();
        }
    }

    cacheSuggestions(word, values) {
        return put(this.suggestions, word, values.filter(value => value !== word).slice(0, 5), maxSuggestions);
    }

    async requestSuggestions(ids, word) {
        if (this.suggesting.has(word) || this.suggesting.size >= maxSuggestions) return;
        const epoch = this.epoch;
        this.suggesting.add(word);
        try {
            const values = await this.worker.suggest(ids, word);
            if (epoch !== this.epoch) return;
            this.cacheSuggestions(word, values);
            this.changed();
            this.notify();
        } catch {
            // The next request can retry. A fault resets all dictionary handles.
        } finally {
            if (epoch === this.epoch) this.suggesting.delete(word);
        }
    }

    check(text) {
        if (this.lastText === text) return this.lastRanges;
        if (!hasCheckableWord(text)) return new Uint8Array();
        const dictionaries = this.ready();
        if (!dictionaries.length) return new Uint8Array();
        const bounds = [], batch = [];
        let byte = 0;
        for (const line of text.split('\n')) {
            const result = this.line(line, dictionaries, batch);
            if (result.unsorted) {
                // Prose ranges are disjoint. Sorting all edges restores the
                // source order regardless of which worker reply arrived first.
                result.ranges.sort((a, b) => a - b);
                result.unsorted = false;
            }
            for (const edge of result.ranges) bounds.push(byte + edge);
            byte += result.length + 1;
        }
        for (let i = 0; i < batch.length; i += maxBatch) {
            void this.checkBatch(dictionaries, batch.slice(i, i + maxBatch));
        }
        this.lastText = text;
        this.lastRanges = new Uint8Array(Uint32Array.from(bounds).buffer);
        return this.lastRanges;
    }

    suggest(word) {
        if (!word || !hasCheckableWord(word) || this.ignored.has(word) || this.learned.has(word)) return [];
        const dictionaries = this.ready();
        if (this.worker) {
            const cached = this.suggestions.get(word);
            if (cached) return cached;
            if (dictionaries.length && !this.pending.has(word) && utf8.encode(word).length <= 512) {
                void this.requestSuggestions(dictionaries, word);
            }
            return [];
        }
        const out = new Set();
        for (const dict of dictionaries) {
            for (const suggestion of dict.suggest(word)) {
                if (suggestion !== word) out.add(suggestion);
                if (out.size === 5) return [...out];
            }
        }
        return [...out];
    }

    learn(word, ignore) {
        word = word.trim();
        if (!word || utf8.encode(word).length > 256) return;
        if (ignore) {
            this.ignored.add(word);
        } else {
            if (this.learned.size < maxLearned) this.learned.add(word);
            const dictionaries = [...this.entries.values()].map(e => e.dictionary).filter(id => id != null);
            if (this.worker) {
                if (dictionaries.length) this.worker.add(dictionaries, word).catch(() => {});
            } else {
                for (const dictionary of dictionaries) dictionary.add(word);
            }
        }
        this.invalidate();
    }

    release() {
        const entries = [...this.entries.values()];
        this.entries.clear();
        this.engineAbort?.abort();
        this.engineAbort = this.engineRequest = this.engine = null;
        this.worker?.close();
        for (const entry of entries) {
            entry.abort.abort();
            if (!this.worker) entry.dictionary?.free();
        }
        this.worker = null;
        this.invalidate();
    }
}

function spelling(memory, doc) {
    let state = reactors.get(memory);
    if (!state) {
        state = new BrowserSpelling(doc);
        reactors.set(memory, state);
    }
    return state;
}

export function mountRuneSpelling(memory, doc, changed) {
    const state = spelling(memory, doc);
    if (!state.listeners.size) {
        const win = doc?.defaultView ?? globalThis;
        state.suspended = false;
        const hide = () => {
            state.suspended = true;
            state.release();
        };
        const show = () => {
            if (!state.suspended) return;
            state.suspended = false;
            state.changed();
            state.notify();
        };
        win.addEventListener?.('pagehide', hide);
        win.addEventListener?.('pageshow', show);
        state.unmount = () => {
            win.removeEventListener?.('pagehide', hide);
            win.removeEventListener?.('pageshow', show);
            state.release();
            state.traps = 0;
        };
    }
    state.listeners.add(changed);
    return () => {
        if (state.listeners.delete(changed) && !state.listeners.size) state.unmount();
    };
}

// The synchronous C ABI sizes the response before Swift allocates its receiving array.
export function createRuneSpellImports(getMemory, doc, available = []) {
    let response;
    return {
        spell_request(op, address, size) {
            const memory = getMemory();
            const state = spelling(memory, doc);
            const input = size > 0 ? decode.decode(new Uint8Array(memory.buffer, address >>> 0, size)) : '';
            response = null;
            switch (op) {
            case 0: response = utf8.encode(JSON.stringify(available)); break;
            case 1: response = utf8.encode(JSON.stringify(doc?.defaultView?.navigator?.languages ?? globalThis.navigator?.languages ?? [])); break;
            case 2: state.select(JSON.parse(input)); break;
            case 3: response = state.check(input); break;
            case 4: response = utf8.encode(JSON.stringify(state.suggest(input))); break;
            case 5: state.learn(input, false); break;
            case 6: state.learn(input, true); break;
            case 7: return state.generation;
            case 8: state.setEngineURL(input); break;
            }
            return response?.length ?? 0;
        },
        spell_read(address, capacity) {
            if (response && capacity === response.length)
                new Uint8Array(getMemory().buffer, address >>> 0, capacity).set(response);
            response = null;
        }
    };
}
