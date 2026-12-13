import test from 'node:test';
import assert from 'node:assert/strict';
import { demoFrame } from '../../Sources/Rune/Resources/Web/rune-webgpu-demo.mjs';

function packet(records, inline = 0) {
    const words = Uint32Array.from([0, records.length + 5, 0x314d4452, inline, 33, 17, ...records]);
    return words.buffer;
}

test('A demo packet keeps the original instance bits at a nonzero WASI address', () => {
    const raw = Array(32).fill(0);
    raw[31] = 0xff800011;
    const memory = packet([1, 38, 0, 1, 0, 0, 0, 0, ...raw]);
    const {commands, inline} = demoFrame(memory, 4, 33, 17);
    assert.equal(inline, 0);
    assert.equal(commands.length, 1);
    assert.equal(commands[0].u[37], 0xff800011);
    assert.equal(commands[0].u.buffer, memory);
    assert.equal(commands[0].f.buffer, memory);
});

test('Reject truncated, incompatible and aliased pass inputs before encoding', () => {
    const decode = memory => demoFrame(memory, 4, 33, 17);
    const bad = /Invalid Rune demo frame/;
    for (const entries of [
        [7, 0], [1], [1, 6, 0, 0], [1, 7, 0, 0, 0, 0, 0, 0, 0],
        [2, 9, 1, 0, 1, 1, 0, 0, 0, 0, 0], // destination is also an input
        [3, 39, ...Array(39).fill(0)], // viewport mismatch
        [4, 27, ...Array(27).fill(0)], // empty grid
        [5, 4, 1, 0, 0, 0], // absent effect records
        [6, 6, 2, 0, 0, 0, 0, 0] // no preceding prepare
    ]) assert.throws(() => decode(packet(entries)), bad);
    const memory = packet([1, 6, 0, 1, 0, 0, 0, 0]);
    assert.throws(() => decode(memory.slice(0, -4)), bad);
    assert.throws(() => demoFrame(memory, 4, 32, 17), bad);
    assert.throws(() => demoFrame(memory, 7, 33, 17), bad);
    assert.throws(() => decode(packet([1, 6, 0, 1, 0, 0, 0, 0], 1)), bad);
    new Uint32Array(memory)[2] = 0x304d4452;
    assert.throws(() => decode(memory), bad);
});
