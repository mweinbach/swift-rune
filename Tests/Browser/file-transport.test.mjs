import assert from 'node:assert/strict';
import test from 'node:test';
import { setImmediate } from 'node:timers/promises';
import { createRuneFileTransport } from '../../Sources/Rune/Resources/Web/rune-web-files.mjs';
import {
    allocateWebFileID, offerWebFiles, settleWebFiles, webFile
} from '../../Sources/Rune/Resources/Web/rune-clipboard.mjs';

function fixture(picked = {}) {
    const offered = new Set(), claimed = new Set(), commands = [], completed = [];
    const memory = new WebAssembly.Memory({initial: 1});
    const wasm = {
        memory,
        rune_web_buffer: () => 0,
        rune_web_file_offer(id) {
            if (offered.has(id)) return 0;
            offered.add(id);
            return 1;
        },
        rune_web_file_settle(id) { offered.delete(id); return claimed.has(id) ? 1 : 0; },
        rune_web_file_next() {
            if (!commands.length) return 0;
            const [code, id, ticket = 0, limit = 0, bytes = []] = commands.shift();
            new Uint32Array(memory.buffer, 0, 4).set([code, id, ticket, limit]);
            new Uint8Array(memory.buffer, 16, bytes.length).set(bytes);
            return 16 + bytes.length;
        },
        rune_web_file_finish(ticket, ok, length) {
            completed.push([ticket, ok, [...new Uint8Array(memory.buffer, 0, length)]]);
        }
    };
    const bridge = createRuneFileTransport(wasm, picked);
    return { offered, claimed, commands, completed, bridge, memory };
}

test('only Swift-claimed files survive settlement and reads are bounded twice', async () => {
    const { offered, claimed, commands, completed, bridge } = fixture();
    let reads = 0;
    const file = { name: 'blob.bin', type: 'application/octet-stream', size: 2,
        async arrayBuffer() { ++reads; return new Uint8Array([1, 2, 3]).buffer; } };
    const files = offerWebFiles([file, file]);
    const id = files[1].id;
    assert.equal(bridge.dispatch({kind: 'clipboardPaste', clipboard: {files}}, () => {
        assert.equal(offered.size, 2);
        claimed.add(id);
        return 42;
    }), 42);
    settleWebFiles(files);
    assert.equal(offered.size, 0);
    assert.equal(webFile(files[0].id), undefined);
    assert.equal(webFile(id), file);
    commands.push([1, id, 11, 1], [1, id, 12, 2], [1, id, 13, 3], [2, id, 14, 0, [9]], [3, id]);
    bridge.drain();
    await setImmediate();
    assert.equal(reads, 2);
    assert.deepEqual(completed, [[11, 0, []], [12, 0, []], [13, 1, [1, 2, 3]], [14, 0, []]]);
    assert.equal(webFile(id), undefined);
});

test('picker writes snapshot bytes before memory growth and serialize reads on the same file', async () => {
    const file = allocateWebFileID();
    let data, releases = 0;
    const selected = {
        get: id => id === file,
        claim: id => id === file,
        release: () => ++releases,
        async write(_id, bytes) { data = bytes; },
        async read() { return data; }
    };
    const { bridge, claimed, commands, completed, memory } = fixture(selected);
    bridge.dispatch({kind: 'fileDialog', files: [{id:file}]}, () => claimed.add(file));
    commands.push([2, file, 1, 0, [4, 5]], [1, file, 2, 2], [2, file, 3, 0, [9]], [3, file]);
    bridge.drain();
    memory.grow(1);
    await setImmediate();
    assert.deepEqual(completed, [[1, 1, []], [2, 1, [4, 5]], [3, 1, []]]);
    assert.deepEqual([...data], [9]);
    assert.equal(releases, 1);
    bridge.dispose();
    assert.equal(releases, 1);
});

test('dispose invalidates outstanding operations and drops late JS replies', async () => {
    let resolve;
    const file = allocateWebFileID();
    let releases = 0;
    const { bridge, claimed, commands, completed } = fixture({
        get: () => true, claim: () => true, release: () => ++releases,
        read: () => new Promise(done => { resolve = done; })
    });
    bridge.dispatch({kind: 'fileDialog', files: [{id:file}]}, () => claimed.add(file));
    commands.push([1, file, 10, 5]);
    bridge.drain();
    await setImmediate();
    bridge.dispose();
    resolve(new Uint8Array([7]));
    await setImmediate();
    assert.equal(releases, 1);
    assert.deepEqual(completed, []);
});

function offsetPayload(offset) {
    const bytes = new Uint8Array(8);
    new DataView(bytes.buffer).setBigUint64(0, BigInt(offset), true);
    return bytes;
}

test('range reads use Blob.slice above 4 GiB, keep the original offset and reject unsafe endpoints', async () => {
    const offset = 2 ** 32 + 13, calls = [];
    const file = {
        size: offset + 3, name:'large.bin',
        arrayBuffer() { assert.fail('the complete file should never be requested'); },
        slice(start, end) {
            calls.push([start, end]);
            return new Blob([new Uint8Array([8, 9, 10])]).slice(start - offset, end - offset);
        }
    };
    const {bridge, claimed, commands, completed, memory} = fixture();
    const files = offerWebFiles([file]);
    const id = files[0].id;
    bridge.dispatch({kind:'clipboardPaste', clipboard:{files}}, () => claimed.add(id));
    settleWebFiles(files);
    commands.push([4,id,1,2,offsetPayload(offset)], [4,id,2,7,offsetPayload(offset + 2)],
        [4,id,3,1,offsetPayload(Number.MAX_SAFE_INTEGER)], [4,id,4,1,offsetPayload(2n ** 61n)],
        [4,id,5,0,offsetPayload(offset)], [4,id,6,2,[1,2]], [3,id]);
    bridge.drain();
    memory.grow(1);
    await setImmediate();
    assert.deepEqual(calls, [[offset, offset + 2], [offset + 2, offset + 9]]);
    assert.deepEqual(completed, [[1,1,[8,9]], [2,1,[10]], [3,0,[]], [4,0,[]], [5,1,[]], [6,0,[]]]);
    assert.equal(webFile(id), undefined);
});

test('a saved file range is sliced from the current FileSystemFileHandle snapshot', async () => {
    const file = allocateWebFileID();
    let bytes = new Uint8Array([1, 2]);
    const {bridge, claimed, commands, completed} = fixture({
        get: () => ({handle: {getFile: async () => new Blob([bytes])}}),
        write: async (_, data) => { bytes = data; },
        claim: () => true, release() {}
    });
    bridge.dispatch({kind:'fileDialog', files:[{id:file}]}, () => claimed.add(file));
    commands.push([2,file,1,0,[4,5,6]], [4,file,2,1,offsetPayload(1)], [4,file,3,8,offsetPayload(7)], [3,file]);
    bridge.drain();
    await setImmediate();
    assert.deepEqual(completed, [[1,1,[]], [2,1,[5]], [3,1,[]]]);
});
