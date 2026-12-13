import assert from 'node:assert/strict';
import { test } from 'node:test';
import { makeCPUFrameTransfer, putCpuRect } from '../../Sources/Rune/Resources/Web/rune-web-cpu-start.mjs';

function transfer({ transparent = false, fail = false, resized = false, deferred = false,
    plan = [3, 7, 3, 3, 43, 34, 2, 3, 37, 46, 41, 20, 16, 30, 20] } = {}) {
    const memory = new WebAssembly.Memory({initial: 1});
    const canvas = {width: resized ? 24 : 48, height: 48};
    new Uint32Array(memory.buffer).set([48, 48, 1, +deferred, 0, 0, 0, 0, 3, 3, 46, 41]);
    const copies = [], strips = [], puts = [];
    let plans = 0;
    const wasm = {
        memory,
        rune_web_buffer: () => 128,
        rune_web_cpu_blit() {
            ++plans;
            memory.grow(1);
            new Uint32Array(memory.buffer, 0, 12).fill(0);
            new Uint32Array(memory.buffer, 128).set(plan);
            return 4 * plan.length;
        },
        rune_web_cpu_rect(index, row, rows) {
            memory.grow(1);
            strips.push([index, row, rows]);
            return rows * (index === 9 ? 10 : 43) * 4;
        }
    };
    const shown = makeCPUFrameTransfer(wasm, transparent)({
        canvas,
        createImageData: (width, height) => ({width, height, data: new Uint8ClampedArray(width * height * 4)}),
        drawImage(source, ...args) {
            assert.equal(source, canvas);
            copies.push(args);
            if (fail) throw Error('Canvas unavailable');
        },
        putImageData(image, x, y, ...rect) { puts.push([x, y, ...rect]); }
    }, 0, 48);
    return {shown, canvas, plans, strips, copies, puts};
}

test('opaque scrolling transfers two strips after an exact retained copy, including after memory growth', () => {
    const {shown, plans, copies, strips, puts} = transfer();
    assert.ok(shown);
    assert.equal(plans, 1);
    assert.deepEqual(copies, [[3, 7, 43, 34, 3, 3, 43, 34]]);
    assert.deepEqual(strips, [[8, 0, 4], [9, 0, 4]]);
    assert.deepEqual(puts, [[0, 37, 3, 0, 43, 4], [0, 16, 20, 0, 10, 4]]);
    const only = transfer({plan: [3, 7, 3, 3, 43, 34, 0]});
    assert.ok(only.shown);
    assert.equal(only.copies.length, 1);
    assert.equal(only.strips.length, 0);
});

test('failed or invalid copies use the ordinary damage rectangles', () => {
    for (const options of [
        {fail: true}, {plan: []}, {plan: [3, 20, 3, 3, 43, 34, 0]},
        {plan: [3, 7, 3, 3, 43, 34, 1]}, {plan: [3, 7, 3, 3, 43, 34, 1, 3, 37, 46, 49]}
    ]) {
        const {shown, plans, copies, strips, puts} = transfer(options);
        assert.ok(shown);
        assert.equal(plans, 1);
        assert.equal(copies.length, options.fail ? 1 : 0);
        assert.deepEqual(strips, [[0, 0, 38]]);
        assert.deepEqual(puts, [[0, 3, 3, 0, 43, 38]]);
    }
});

test('transparent and resized canvases skip copies and deferred frames leave the old surface intact', () => {
    for (const options of [{transparent: true}, {resized: true}]) {
        const {shown, plans, strips} = transfer(options);
        assert.ok(shown);
        assert.equal(plans, 0);
        assert.deepEqual(strips, [[0, 0, 38]]);
    }
    const {shown, canvas, plans, strips} = transfer({resized: true, deferred: true});
    assert.equal(shown, false);
    assert.equal(canvas.width, 24);
    assert.equal(plans, 0);
    assert.deepEqual(strips, []);
});

test('a tall frame reuses one bounded strip across uploads and memory growth', () => {
    const width = 1290, height = 2800;
    const memory = new WebAssembly.Memory({initial: 2});
    const uploads = [], allocations = [];
    let expected = 0;
    const draw = makeCPUFrameTransfer({
        memory, rune_web_buffer: () => 128,
        rune_web_cpu_rect(index, row, count) {
            assert.equal(index, 0);
            assert.equal(row, expected);
            expected += count;
            if (row === 0 || row === 256) memory.grow(1);
            const stride = width * 4;
            const pixels = new Uint8Array(memory.buffer, 128, stride * count);
            for (let i = 0; i < count; ++i) pixels.fill((row + i) % 251, i * stride, (i + 1) * stride);
            return pixels.length;
        }
    });
    const context = {
        canvas: {width, height},
        createImageData(w, h) {
            allocations.push([w, h]);
            return {width:w, height:h, data:new Uint8ClampedArray(w * h * 4)};
        },
        putImageData(image, dx, dy, x, y, w, h) {
            assert.deepEqual([dx, x, y, w], [0, 0, 0, width]);
            assert.equal(image.data.length, width * 256 * 4);
            assert.equal(image.data[0], (dy - 101) % 251);
            assert.equal(image.data[w * h * 4 - 1], (dy + h - 102) % 251);
            uploads.push([dy, h]);
        }
    };
    for (let i = 0; i < 2; ++i) {
        expected = 0;
        uploads.length = 0;
        new Uint32Array(memory.buffer, 0, 12).set([width,height,1,0,0,0,0,0,0,101,width,618]);
        assert.equal(draw(context, 0, 48), true);
        assert.equal(expected, 517);
        assert.deepEqual(uploads, [[101,256], [357,256], [613,5]]);
    }
    assert.deepEqual(allocations, [[width,256]]);
});

test('BGRA strips keep the page Y offset and unpremultiply aligned and unaligned rows', () => {
    for (const offset of [0, 1]) {
        const data = new Uint8Array(5 * 4 * 4 + offset).subarray(offset);
        for (let row = 0; row < 5; ++row) data.set([0, 32, 64, 128, 40 + row, 2, 9, 255], row * 16 + 4);
        const image = {width:4, height:2, data:new Uint8ClampedArray(32)};
        const calls = [];
        const context = {putImageData(img, dx, dy, x, y, w, h) {
            calls.push([dx, dy, x, y, w, h]);
            assert.deepEqual([...img.data.subarray(4, 12)], [128, 64, 0, 128, 9, 2, 40 + dy - 501, 255]);
        }};
        putCpuRect(context, image, data, 4, 1, 501, 2, 5, false, true);
        assert.deepEqual(calls, [[0,501,1,0,2,2], [0,503,1,0,2,2], [0,505,1,0,2,1]]);
    }
});
