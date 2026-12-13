// The host owns File objects. Swift claims them synchronously while dispatching
// the event, then queues asynchronous reads, writes and final releases.
import { claimWebFile, releaseWebFile, readWebFile, webFile } from './rune-clipboard.mjs';

const offeredFiles = { claim: claimWebFile, release: releaseWebFile, read: readWebFile, get: webFile };

// The picker can hold a File, a file-system access handle, or a writable-only
// download. Resolve the File at execution time so a preceding write is visible.
export async function readBlobRange(source, offset, length) {
    if (!Number.isSafeInteger(offset) || offset < 0 || !Number.isSafeInteger(length) || length < 0
        || length > 0x7fffffff || !Number.isSafeInteger(offset + length)) return;
    if (!length) return new Uint8Array(0);
    const item = source?.handle ?? source?.file ?? source;
    const file = item?.getFile ? await item.getFile() : item;
    if (typeof file?.slice !== 'function') return;
    const chunk = file.slice(offset, offset + length);
    if (chunk.size > length) return;
    const data = new Uint8Array(await chunk.arrayBuffer());
    if (data.byteLength <= length) return data;
}

export function createRuneFileTransport(wasm, picked) {
    if (!wasm.rune_web_file_offer || !wasm.rune_web_file_settle
        || !wasm.rune_web_file_next || !wasm.rune_web_file_finish) return null;
    const owned = new Map();
    let disposed = false;

    function dispatch(event, invoke) {
        const descriptors = event.files ?? event.clipboard?.files;
        if (disposed || !descriptors?.length) return invoke();
        const source = event.kind === 'fileDialog' || event.kind === 'file_dialog' ? picked : offeredFiles;
        const offers = [];
        try {
            for (const { id } of descriptors) {
                if (Number.isInteger(id) && id > 0 && id <= 0xffffffff && !owned.has(id)
                    && source.get(id) && wasm.rune_web_file_offer(id)) offers.push(id);
            }
            return invoke();
        } finally {
            for (const id of offers) {
                if (wasm.rune_web_file_settle(id) && source.claim(id)) {
                    owned.set(id, { source, tail: Promise.resolve() });
                }
            }
        }
    }

    function finish(ticket, bytes) {
        if (disposed) return;
        if (!bytes) {
            wasm.rune_web_file_finish(ticket, 0, 0);
            return;
        }
        if (bytes.byteLength) {
            const address = wasm.rune_web_buffer(bytes.byteLength);
            new Uint8Array(wasm.memory.buffer, address, bytes.byteLength).set(bytes);
        }
        wasm.rune_web_file_finish(ticket, 1, bytes.byteLength);
    }

    async function perform(entry, operation, file, ticket, limit, payload) {
        if (disposed) return;
        if (operation === 3) {
            entry.source.release(file);
            owned.delete(file);
            return;
        }
        let result;
        try {
            if (operation === 1) {
                const bytes = await entry.source.read(file, limit);
                if (bytes && bytes.byteLength <= limit) result = bytes;
            } else if (operation === 4 && payload?.byteLength === 8) {
                const offset = Number(new DataView(payload.buffer, payload.byteOffset, 8).getBigUint64(0, true));
                result = await readBlobRange(entry.source.get(file), offset, limit);
            } else if (operation === 2 && entry.source.write) {
                await entry.source.write(file, payload);
                result = new Uint8Array(0);
            }
        } catch {
            // The Swift continuation distinguishes failure from an empty file.
        }
        finish(ticket, result);
    }

    function drain() {
        if (disposed) return;
        for (;;) {
            const length = wasm.rune_web_file_next();
            if (!length) break;
            if (length < 16) throw new Error('Malformed Rune file command');
            const address = wasm.rune_web_buffer(0);
            const [operation, file, ticket, limit] = new Uint32Array(wasm.memory.buffer, address, 4);
            const entry = owned.get(file);
            if (!entry) {
                if (ticket) finish(ticket);
                continue;
            }
            // The next command or callback can grow WebAssembly memory or reuse
            // this exact buffer. Copy write data before queueing any promises.
            const payload = operation === 2 || (operation === 4 && length === 24)
                ? new Uint8Array(wasm.memory.buffer, address + 16, length - 16).slice()
                : undefined;
            // Preserve order on a single writable file without serializing
            // unrelated reads or holding a file after its last operation.
            entry.tail = entry.tail.then(() => perform(entry, operation, file, ticket, limit, payload));
        }
    }

    function dispose() {
        disposed = true;
        for (const [file, { source }] of owned) source.release(file);
        owned.clear();
    }

    return { dispatch, drain, dispose };
}
