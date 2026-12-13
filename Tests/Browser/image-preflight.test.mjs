import assert from 'node:assert/strict';
import test from 'node:test';
import { createRuneImageDecoder, decodeImage } from '../../Sources/Rune/Resources/Web/rune-web-images.mjs';

function useBitmap(t, sourceWidth, sourceHeight) {
    const calls = { images: [], canvases: [], draws: [], closes: 0 };
    t.after(() => {
        delete globalThis.createImageBitmap;
        delete globalThis.OffscreenCanvas;
    });
    globalThis.createImageBitmap = async (blob, options) => {
        calls.images.push({ blob, options });
        return {
            width: options.resizeWidth || sourceWidth,
            height: options.resizeHeight || sourceHeight,
            close() { calls.closes++; },
        };
    };
    globalThis.OffscreenCanvas = class {
        constructor(width, height) {
            calls.canvases.push([width, height]);
        }
        getContext() {
            return {
                drawImage(_bitmap, ...args) { calls.draws.push(args); },
                getImageData(x, y, w, h) { return { data: new Uint8ClampedArray(w * h * 4).fill(13) }; }
            };
        }
    };
    return calls;
}

test('predictable orientation uses a high-quality bitmap resize before the first canvas', async t => {
    const calls = useBitmap(t, 24_000, 12_000);
    const bytes = Uint8Array.of(1, 2, 3);
    const result = decodeImage(bytes, 'image/jpeg', 100, 25_000, 100, 100, 50);
    bytes.fill(0);
    const [w, h, pixels] = await result;
    assert.deepEqual([w, h, pixels.length], [100, 50, 20_000]);
    assert.deepEqual(calls.canvases, [[100, 50]]);
    assert.deepEqual(calls.draws, [[0, 0]]);
    assert.equal(calls.closes, 1);
    const { blob, options } = calls.images[0];
    assert.deepEqual([...new Uint8Array(await blob.arrayBuffer())], [1, 2, 3]);
    assert.deepEqual(options, {
        imageOrientation: 'from-image', colorSpaceConversion: 'default',
        resizeWidth: 100, resizeHeight: 50, resizeQuality: 'high',
    });
});

test('unknown orientation fits the decoded upright dimensions and enforces each budget', async t => {
    const calls = useBitmap(t, 120, 800);
    const [w, h] = await decodeImage(new Uint8Array(2), '', 51, 800, 51);
    assert.deepEqual([w, h], [8, 51]);
    assert.deepEqual(calls.draws, [[0, 0, 8, 51]]);
    await assert.rejects(decodeImage(new Uint8Array(2), '', 51, 799, 51), /over 799/);
    await assert.rejects(decodeImage(new Uint8Array(2), '', 51, 800, 52), /over 51/);
    await assert.rejects(decodeImage(new Uint8Array(2), '', 51, 800, 51, 8, 52), /over 51/);
    assert.equal(calls.closes, 4);
    assert.deepEqual(calls.canvases, [[8, 51]]);
});

function reactor(t) {
    const memory = new WebAssembly.Memory({ initial: 1 });
    const address = 4096;
    const wasm = {
        memory, rune_web_buffer: () => address,
        rune_web_image_frame() { assert.fail('Unexpected pixels'); },
        rune_web_image_finish() { assert.fail('Unexpected result'); },
    };
    const decoder = createRuneImageDecoder(() => wasm);
    t.after(() => decoder.dispose());
    return { wasm, address, decoder };
}

test('the host applies the actual Swift preflight reply and tolerates shared memory growth', async t => {
    const calls = useBitmap(t, 10_000, 2500);
    const { wasm, address, decoder } = reactor(t);
    const request = Uint8Array.of(137, 80, 78, 71, 13, 10, 26, 10, 0, 0, 0, 13,
        73, 72, 68, 82, 0, 0, 39, 16, 0, 0, 9, 196);
    new Uint8Array(wasm.memory.buffer, 128, request.length).set(request);
    wasm.rune_web_image_preflight = (id, len, svg) => {
        assert.deepEqual([id, len, svg], [7, request.length, 0]);
        assert.deepEqual(new Uint8Array(wasm.memory.buffer, address, len), request);
        wasm.memory.grow(1);
        new Uint32Array(wasm.memory.buffer, address, 8).set([16, 10_000, 16, 16, 4, 0, 4096, 0]);
        return 32;
    };
    let emitted = 0;
    wasm.rune_web_image_frame = (id, width, height) => {
        assert.deepEqual([id, width, height], [7, 16, 4]);
        assert.equal(new Uint8Array(wasm.memory.buffer, address, 1)[0], 13);
        emitted++;
        return 1;
    };
    const result = new Promise(resolve => {
        wasm.rune_web_image_finish = (...args) => resolve(args);
    });
    decoder.start(7, 128, request.length, 16, 0);
    assert.deepEqual(await result, [7, 1, 0]);
    assert.equal(emitted, 1);
    assert.deepEqual(calls.canvases, [[16, 4]]);
    assert.equal(calls.closes, 1);
});

test('Swift refusal prevents both allocation and duplicate completion', async t => {
    const calls = useBitmap(t, 1, 1);
    const { wasm, decoder } = reactor(t);
    let checks = 0;
    wasm.rune_web_image_preflight = () => { checks++; return 0; };
    decoder.start(99, 0, 10, 0, 0);
    await new Promise(resolve => setImmediate(resolve));
    assert.equal(checks, 1);
    assert.equal(calls.images.length, 0);
});

test('an abandoned URL cancels the in-flight body and never reenters Swift', async t => {
    const { wasm, decoder } = reactor(t);
    let aborted = false;
    t.mock.method(globalThis, 'fetch', async (_url, { signal }) => {
        return new Promise((_resolve, reject) => {
            signal.addEventListener('abort', () => {
                aborted = true;
                reject(signal.reason);
            }, { once: true });
        });
    });
    const url = new TextEncoder().encode('https://test.invalid/asset.gif');
    new Uint8Array(wasm.memory.buffer, 32, url.length).set(url);
    decoder.start(9, 32, url.length, 0, 1);
    await new Promise(resolve => setImmediate(resolve));
    decoder.start(9, 0, 0, 0, 3);
    await new Promise(resolve => setImmediate(resolve));
    assert.equal(aborted, true);
});
