import assert from 'node:assert/strict';
import {test} from 'node:test';
import {RuneCycleScene} from '../../Sources/Rune/Resources/Web/rune-web-cycles.mjs';
import {RuneInstanceUploads} from '../../Sources/Rune/Resources/Web/rune-instance-uploads.mjs';

const width = 500, height = 120, count = 9, serial = 21;
function decode(decoder, bytes) {
    return decoder.decode(bytes, 0, bytes.byteLength, 8192);
}
function full() {
    // The serial after a one-byte glyph and four-byte image is unaligned.
    const bytes = new ArrayBuffer(56 + count * 128 + 5 + 4);
    new Uint32Array(bytes, 0, 14).set([0x32475352, width, height, 71 | 16384, count, 1, 1, 1, 1, 0, 0, 0, 0x3f800000, 0]);
    const src = new Float32Array(bytes, 56, count * 32);
    for (let i = 0; i < count; i++) src.set([i, 20, 10, 10], i * 32);
    src[32 + 17] = 7;
    src[2 * 32 + 17] = 2;
    new DataView(bytes).setUint32(bytes.byteLength - 4, serial, true);
    return bytes;
}
function loop(...indices) {
    const bytes = new ArrayBuffer(40 + indices.length * 132);
    const words = new Uint32Array(bytes), f = new Float32Array(bytes);
    words.set([0x32435352, width, height, serial, count, indices.length]);
    f.set([0, 0.5, 0.25, 1], 6);
    indices.forEach((slot, i) => {
        const base = 10 + i * 33;
        words[base] = slot;
        f.set([slot + 10, 20, 8, 9], base + 1);
        if (slot === 1) f.set([1, 7], base + 17);
        if (slot === 2) f.set([2, 1], base + 18);
        words[base + 32] = 0x7fc01234;
    });
    return bytes;
}

test('a retained loop owns its instance bits, coalesces slots and invalidates old damage', () => {
    const decoder = new RuneCycleScene(), bytes = full();
    const first = decode(decoder, bytes);
    assert.equal(first.retainCycleTarget, false);
    new Uint8Array(bytes).fill(255);
    const changes = loop(1, 2, 6);
    const moved = decode(decoder, changes);
    new Uint8Array(changes).fill(0);
    assert.deepEqual(moved.cycleRuns, [[1, 3], [6, 7]]);
    assert.equal(moved.damage, null);
    assert.equal(moved.instances[32], 11);
    assert.equal(moved.instances[32 * 5], 5);
    assert.equal(new Uint32Array(moved.instances.buffer)[32 * 7 - 1], 0x7fc01234);
    assert.deepEqual([...moved.clear], [0, 0.5, 0.25, 1]);
    const clearOnly = decode(decoder, loop());
    assert.deepEqual(clearOnly.cycleRuns, []);
    assert.equal(clearOnly.instances[32], 11);
});

test('malformed or stale loop packets leave the entire retained scene intact', () => {
    const decoder = new RuneCycleScene();
    assert.throws(() => decode(decoder, loop(4)), /matching/);
    decode(decoder, full());
    const before = decoder.kept.instances.slice(), clear = decoder.kept.clear.slice();
    const corrupt = (offset, word) => {
        const packet = loop(1, 4);
        new Uint32Array(packet)[offset] = word;
        return packet;
    };
    for (const bytes of [loop(1, count), loop(2, 2), loop(5, 4), loop(3).slice(0, -4),
            corrupt(1, 1), corrupt(2, 1), corrupt(3, serial + 1), corrupt(4, count + 1),
            corrupt(6, 0x7f800000), corrupt(44, 0x7fc00000), corrupt(61, 0x40000000)]) {
        assert.throws(() => decode(decoder, bytes), /Rune/);
        assert.deepEqual(decoder.kept.instances, before);
        assert.deepEqual(decoder.kept.clear, clear);
    }
    decode(decoder, loop(1));
    assert.equal(decoder.kept.instances[32], 11);
});

test('sparse loop uploads bind new image and glyph pages, including after a buffer replacement', () => {
    const decoder = new RuneCycleScene(), uploader = new RuneInstanceUploads();
    const prepare = (bytes, replaced = false) => {
        const scene = decode(decoder, bytes), writes = [];
        uploader.prepare({...scene, paged: true, imagePages: [{}, {}], glyphPages: [{}, {}]},
            replaced, (first, end) => writes.push([first, end]));
        return writes;
    };
    assert.deepEqual(prepare(full(), true), [[0, count]]);
    assert.deepEqual(prepare(loop(1, 2, 7)), [[1, 3], [7, 8]]);
    assert.equal(uploader.runs.length, 3);
    assert.deepEqual(prepare(loop(1, 2, 7)), []);
    assert.deepEqual(prepare(loop(5), true), [[0, count]]);
});
