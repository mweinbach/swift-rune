// Per-reactor RW01 client for the Hunspell worker. Dictionary handles belong
// to one instance. Nothing from a terminated instance may enter a later cache.
import { decodeSpellSuggestions } from './rune-spellbook.mjs';
import { spawnSpellWorker, postSpellWorkerRequest, terminateSpellWorker } from './rune-web-spell-worker.mjs';
import {
    allocateWireFrame, decodeWireFrame, WIRE_HEADER_BYTES, WIRE_KIND_REQUEST,
    WIRE_KIND_REPLY_OK, WIRE_KIND_REPLY_ERR,
} from './rune-web-wasm-worker.mjs';

const LOAD = 1, FREE = 2, CHECK = 3, SUGGEST = 4, ADD = 5;
const MAX_PER_DICTIONARY = 12;
const MAX_REPLY = 96 * 1024;
const MAX_PENDING = 128;
const encoder = new TextEncoder();

function appendWords(parts, words) {
    parts.push(words.length);
    for (const word of words) {
        const bytes = encoder.encode(word);
        parts.push(bytes.length, bytes);
    }
}

function requestFrame(id, op, parts) {
    const length = parts.reduce((n, part) => n + (typeof part === 'number' ? 4 : part.byteLength), 1);
    const bytes = allocateWireFrame(WIRE_KIND_REQUEST, id, length);
    const view = new DataView(bytes.buffer);
    let offset = WIRE_HEADER_BYTES;
    bytes[offset++] = op;
    for (const part of parts) {
        if (typeof part === 'number') {
            view.setUint32(offset, part, true);
            offset += 4;
        } else {
            bytes.set(part, offset);
            offset += part.byteLength;
        }
    }
    return bytes;
}

export function decodeWordBatch(bytes, count) {
    const view = new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength);
    if (bytes.length < 4 + count || view.getUint32(0, true) !== count) throw new RangeError('Invalid check count');
    const statuses = bytes.subarray(4, 4 + count);
    if (statuses.some(status => status > 2)) throw new RangeError('Invalid spelling status');
    const suggestions = new Map();
    let offset = 4 + count;
    if (offset < bytes.length) {
        const size = view.getUint32(offset, true);
        offset += 4;
        if (size > 16) throw new RangeError('Too many inline suggestions');
        for (let i = 0; i < size; ++i) {
            const index = view.getUint32(offset, true), length = view.getUint32(offset + 4, true);
            offset += 8;
            if (index >= count || length > bytes.length - offset) throw new RangeError('Invalid suggestion span');
            suggestions.set(index, decodeSpellSuggestions(bytes.subarray(offset, offset + length)));
            offset += length;
        }
        if (offset !== bytes.length) throw new RangeError('Trailing check bytes');
    }
    return { statuses, suggestions };
}

class SpellWorkerClient {
    #handle;
    #onFault;
    #pending = new Map();
    #next = 0;
    #closed = false;

    // Await initialization before handing the client to a dictionary load.
    // CSP restrictions and unsupported Worker APIs select the local engine.
    start(module, signal, onFault) {
        if (signal.aborted) return null;
        return new Promise(resolve => {
            let starting = true;
            const finish = ready => {
                if (!starting) return;
                starting = false;
                clearTimeout(timeout);
                signal.removeEventListener('abort', cancel);
                if (ready) this.#onFault = onFault;
                else this.close();
                resolve(ready ? this : null);
            };
            const cancel = () => finish(false);
            const timeout = setTimeout(cancel, 5000);
            signal.addEventListener('abort', cancel, {once: true});
            this.#handle = spawnSpellWorker(module, () => finish(true), cancel,
                (bytes, fatal) => this.#reply(bytes, fatal),
                () => starting ? cancel() : this.#fault());
        });
    }

    close() {
        if (this.#closed) return;
        this.#closed = true;
        terminateSpellWorker(this.#handle);
        for (const item of this.#pending.values()) {
            clearTimeout(item.timer);
            item.reject(new Error('Spell worker closed'));
        }
        this.#pending.clear();
        this.#onFault = null;
    }

    #fault() {
        const notify = this.#onFault;
        this.close();
        // postMessage can fail synchronously inside a Swift checker.
        if (notify) queueMicrotask(() => notify(this));
    }

    #reply(bytes, fatal) {
        const frame = decodeWireFrame(bytes, MAX_REPLY);
        if (fatal || !frame.ok || (frame.kind !== WIRE_KIND_REPLY_OK && frame.kind !== WIRE_KIND_REPLY_ERR)
            || (frame.kind === WIRE_KIND_REPLY_ERR && frame.payload[0] === 2)) {
            this.#fault();
            return;
        }
        const item = this.#pending.get(frame.requestId);
        if (!item) return;
        this.#pending.delete(frame.requestId);
        clearTimeout(item.timer);
        if (frame.kind === WIRE_KIND_REPLY_OK) item.resolve(frame.payload);
        else item.reject(new Error('Spell worker rejected request'));
    }

    async #request(op, parts) {
        if (this.#closed || this.#pending.size >= MAX_PENDING) throw new Error('Spell worker unavailable');
        do { this.#next = (this.#next + 1) >>> 0 || 1; } while (this.#pending.has(this.#next));
        const id = this.#next;
        const frame = requestFrame(id, op, parts);
        return new Promise((resolve, reject) => {
            const timer = setTimeout(() => this.#fault(), op === LOAD ? 10_000 : 2000);
            this.#pending.set(id, { resolve, reject, timer });
            if (!postSpellWorkerRequest(this.#handle, frame)) this.#fault();
        });
    }

    async load(aff, dic, learned) {
        const parts = [aff.length, dic.length, learned.length, aff, dic];
        for (const word of learned) {
            const bytes = encoder.encode(word);
            parts.push(bytes.length, bytes);
        }
        const result = await this.#request(LOAD, parts);
        if (result.length !== 4) throw new RangeError('Invalid dictionary handle');
        const id = new DataView(result.buffer, result.byteOffset, 4).getInt32(0, true);
        if (id < 0) throw new RangeError('Invalid dictionary handle');
        return id;
    }

    free(id) { return this.#request(FREE, [id]); }

    async check(ids, words) {
        const parts = [ids.length, ...ids, MAX_PER_DICTIONARY];
        appendWords(parts, words);
        return decodeWordBatch(await this.#request(CHECK, parts), words.length);
    }

    async suggest(ids, word) {
        const bytes = encoder.encode(word);
        return decodeSpellSuggestions(await this.#request(SUGGEST,
            [ids.length, ...ids, MAX_PER_DICTIONARY, bytes.length, bytes]));
    }

    add(ids, word) {
        const bytes = encoder.encode(word);
        return this.#request(ADD, [ids.length, ...ids, bytes.length, bytes]);
    }
}

export function openSpellWorker(module, signal, onFault) {
    return new SpellWorkerClient().start(module, signal, onFault);
}
