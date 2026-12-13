import assert from 'node:assert/strict';
import test from 'node:test';
import {decodeRuneScene} from '../../Sources/Rune/Resources/Web/rune-web-packet.mjs';
import {pagedPacket} from './image-page-scene.mjs';

function marker(tag) {
    const data = new Float32Array(32);
    if (tag === 1) { data[17] = 13; data[18] = 1; }
    else { data[17] = 8; data[19] = tag; }
    return data;
}

function packet(options = {}) {
    return pagedPacket({
        width: 8, height: 4, glyphs: Uint8Array.of(43), sequence: 9, previous: 4,
        pages: [{width: 1, height: 1, data: Uint8Array.of(0, 1, 2, 3)}],
        instances: [marker(1), marker(4), marker(6), marker(7)],
        fadeStops: [0x26fe01, 0x40ffff],
        filters: [[1, 4, [.5, -1.25]], [0, 1, [1]], [3, 7, [0]], [2, 6, [15]]],
        ...options
    });
}
const decode = (bytes, length = bytes.length) => decodeRuneScene(bytes.buffer, bytes.byteOffset, length, 2048, 5);

test('filter records survive WASM memory reuse and preserve subsequent unaligned page headers', () => {
    const bytes = packet();
    const memory = new Uint8Array(bytes.length + 4);
    memory.set(bytes, 4);
    const scene = decode(memory.subarray(4));
    assert.equal(scene.sequence, 9);
    assert.equal(scene.glyphs.data[0], 43);
    assert.deepEqual([...scene.images.data], [0, 1, 2, 3]);
    memory.fill(0);
    assert.deepEqual(scene.fadeStops, [0x26fe01, 0x40ffff]);
    assert.equal(scene.layerFilters.size, 4);
    assert.equal(scene.layerFilters.get(0).tag, 1);
    assert.equal(scene.layerFilters.get(1).tag, 4);
    assert.equal(scene.layerFilters.get(1).values.length, 40);
    assert.equal(scene.layerFilters.get(1).values[1], -1.25);
    assert.equal(scene.layerFilters.get(2).values[0], 15);
    assert.equal(scene.layerFilters.get(3).tag, 7);
});

test('legacy RSG3 omits optional tables', () => {
    const scene = decode(packet({fadeStops: null, filters: []}));
    assert.equal(scene.layerFilters, undefined);
    assert.deepEqual(scene.fadeStops, [0, 0]);
    assert.equal(scene.glyphs.data[0], 43);
});

test('filter records reject dangling, duplicate, nonfinite and wrong-kind values', () => {
    for (const filters of [[[4, 4, []]], [[0, 0, []]], [[0, 4, []]], [[1, 6, []]], [[2, 6, []], [2, 6, []]]]) {
        assert.throws(() => decode(packet({filters})), /Invalid Rune filter marker/);
    }
    for (const c of [NaN, Infinity, -Infinity]) {
        assert.throws(() => decode(packet({filters: [[3, 7, [c]]]})), /Invalid Rune filter uniforms/);
    }
});

test('truncation checks respect declared packet length with trailing WASM memory', () => {
    const bytes = packet();
    const end = 56 + 4 * 128;
    assert.throws(() => decode(bytes, end + 7), /Truncated Rune atlas sequence/);
    assert.throws(() => decode(bytes, end + 15), /Truncated Rune fade stops/);
    assert.throws(() => decode(bytes, end + 19), /Truncated Rune filter count/);
    assert.throws(() => decode(bytes, end + 20 + 4 * 168 - 1), /Invalid Rune filter count/);
});

function shadowChunk(start, total = 16, index = 0) {
    const size = Math.min(4, total - start);
    const rows = [12, 14, 16, 18, start, size, total, 0];
    for (let i = start; i < start + size; ++i) {
        rows.push(i, -i, i / 2, 0, i / 32, 0, 0, .5);
    }
    return [index, 8, rows];
}

test('a single alpha-cast layer carries all 16 shadows in order through WASM reuse', () => {
    const bytes = packet({ instances: [marker(8)], filters: [0, 4, 8, 12].map(i => shadowChunk(i)) });
    const { layerFilters } = decode(bytes);
    bytes.fill(0);
    assert.equal(layerFilters.size, 1);
    const stack = layerFilters.get(0);
    assert.equal(stack.tag, 8);
    assert.equal(stack.entries.length, 16);
    for (const [i, { x, y, sigma, color }] of stack.entries.entries()) {
        assert.deepEqual([x, y, sigma, ...color], [i, -i, i / 2, i / 32, 0, 0, .5]);
    }
});

test('alpha-cast decoder validates ordered, consistent chunks before allocation', () => {
    const read = filters => decode(packet({ instances: [marker(8)], filters }));
    const a = shadowChunk(0, 5), b = shadowChunk(4, 5);
    assert.equal(read([a, b]).layerFilters.get(0).entries.length, 5);
    assert.throws(() => read([a]), /Truncated Rune shadow/);
    for (const filters of [[a, a], [b, a], [a, b, b], [a, shadowChunk(4, 6)]]) {
        assert.throws(() => read(filters), /Invalid Rune shadow chunk/);
    }
    for (const [word, value] of [[0, -1], [4, -1], [5, .5], [6, 0], [6, 17], [10, 65], [10, -1], [15, 0]]) {
        const invalid = shadowChunk(0, 1);
        invalid[2][word] = value;
        assert.throws(() => read([invalid]), /Invalid Rune shadow/);
    }
    const changed = shadowChunk(4, 5);
    changed[2][0] = 0;
    assert.throws(() => read([a, changed]), /Invalid Rune shadow chunk/);
});
