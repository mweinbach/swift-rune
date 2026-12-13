import assert from 'node:assert/strict';
import { test } from 'node:test';
import { decodeOutlineUpload, syncOutlineStore } from '../../Sources/Rune/Resources/Web/rune-web-outlines.mjs';

function packet(first, used, { store = 1, generation = 2, high = 3, count = Math.max(0, used - first) } = {}) {
    // Both the WASI packet and this descriptor start at nonzero offsets.
    const data = new DataView(new ArrayBuffer(24 + 32 + count * 16), 8);
    new Uint32Array(data.buffer, 24, 8).set([store, 0, 1, 2, generation, high, first, used]);
    for (let n = 0; n < count * 4; n++) data.setUint32(48 + n * 4, first * 4 + n, true);
    return data;
}
function upload(...args) {
    const data = packet(...args);
    return decodeOutlineUpload(data, 16, data.byteLength);
}
function recording() {
    const calls = [], renderer = {};
    const backend = {
        allocate(width, rows) {
            calls.push(['allocate', width, rows]);
            return {texture: {}, rows};
        },
        preserve(previous, next, width, rows) {
            assert.notEqual(previous.texture, next.texture);
            calls.push(['preserve', width, rows]);
        },
        write(next, x, y, width, height, values) {
            if (backend.reject) throw Error('write');
            assert.equal(values.length, width * height * 4);
            assert.equal(values[0], (y * 1024 + x) * 4);
            assert.equal(values.at(-1), values[0] + values.length - 1);
            calls.push(['write', x, y, width, height]);
        },
        free() { calls.push(['free']); }
    };
    return { backend, calls, renderer, submit: change => syncOutlineStore(renderer, change, backend) };
}

test('outline descriptor retains full store identity and 64-bit generation and validates declared extents', () => {
    const initial = upload(0, 1);
    assert.notEqual(initial.key, upload(0, 1, { store: 2 }).key);
    assert.notEqual(initial.key, upload(0, 1, { generation: 4 }).key);
    assert.notEqual(initial.key, upload(0, 1, { high: 4 }).key);
    assert.throws(() => decodeOutlineUpload(packet(0, 1), 16, 47), /Truncated/);
    for (const [first, used, count] of [[0,0,0], [2,1,0], [0,2,1], [0,1024 * 2048 + 1,0]]) {
        assert.throws(() => upload(first, used, { count }), /Invalid Rune outline/);
    }
    assert.equal(upload(1024 * 2048, 1024 * 2048).words.byteLength, 0);
});

test('uploads each prefix once and preserves old GPU rows while growing', () => {
    const { calls, submit, renderer } = recording();
    const initial = upload(0, 1022);
    submit(initial);
    submit(initial);
    submit(upload(1022, 1022));
    const growth = upload(1022, 4100);
    submit(growth);
    submit(growth);
    assert.deepEqual(calls, [
        ['allocate',1024,4], ['write',0,0,1022,1],
        ['allocate',1024,8], ['preserve',1024,1],
        ['write',1022,0,2,1], ['write',0,1,1024,3], ['write',0,4,4,1], ['free']
    ]);
    assert.equal(renderer.outlineStore.used, 4100);
    assert(!('words' in renderer.outlineStore));
    assert.throws(() => submit(upload(4101, 4102)), /prefix/);
    assert.throws(() => submit(upload(1, 2, { high: 4 })), /prefix/);
    submit(upload(0, 1, { high: 4 }));
    assert.deepEqual(calls.at(-1), ['write',0,0,1,1]);
    assert.equal(renderer.outlineStore.used, 1);
});

test('failure rolls back a grow and invalidates a partially overwritten texture', () => {
    const { calls, submit, renderer, backend } = recording();
    assert.throws(() => submit(upload(1, 2)), /prefix/);
    submit(upload(0, 100));
    const initial = renderer.outlineStore;
    backend.reject = true;
    assert.throws(() => submit(upload(100, 4100)), /write/);
    assert.equal(renderer.outlineStore, initial);
    assert.equal(initial.used, 100);
    assert.deepEqual(calls.at(-1), ['free']);
    assert.throws(() => submit(upload(100, 200)), /write/);
    assert.equal(initial.used, 0);
    backend.reject = false;
    assert.throws(() => submit(upload(100, 200)), /prefix/);
    submit(upload(0, 200));
    assert.equal(renderer.outlineStore.used, 200);
});
