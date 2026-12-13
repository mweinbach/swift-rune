import assert from 'node:assert/strict';
import test from 'node:test';
import {mountRuneCaptures, readRuneCanvas} from '../../Sources/Rune/Resources/Web/rune-web-capture.mjs';

function mockGL() {
    const state = new Map(), calls = [];
    const gl = {
        READ_FRAMEBUFFER_BINDING:1, READ_FRAMEBUFFER:2, PIXEL_PACK_BUFFER_BINDING:3, PIXEL_PACK_BUFFER:4,
        PACK_ALIGNMENT:5, PACK_ROW_LENGTH:6, PACK_SKIP_PIXELS:7, PACK_SKIP_ROWS:8,
        READ_BUFFER:9, BACK:10, RGBA:11, UNSIGNED_BYTE:12, drawingBufferWidth:90, drawingBufferHeight:100,
        isContextLost:() => false, getParameter:id => state.get(id), pixelStorei:(id, v) => state.set(id, v),
        bindBuffer:(_, b) => state.set(3, b), bindFramebuffer:(_, f) => state.set(1, f), readBuffer:b => state.set(9, b),
        readPixels(x, y, w, h, format, type, data) {
            assert.deepEqual([...state.values()], [null, null, 4, 0, 0, 0, 10]);
            calls.push([x, y, w, h, format, type]);
            for (let row = 0; row < h; row++) data.fill(row + 1, row * w * 4, (row + 1) * w * 4);
        }
    };
    for (const [id, value] of [[1, {}], [3, {}], [5, 8], [6, 31], [7, 5], [8, 17], [9, 0]]) state.set(id, value);
    return {gl, calls, state};
}

test('cropped GL readback restores state and converts bottom-up storage in place', async () => {
    const {gl, calls, state} = mockGL();
    const saved = new Map(state);
    const {format, data} = await readRuneCanvas({gl}, 7, 11, 2, 3);
    assert.deepEqual(calls, [[7, 86, 2, 3, gl.RGBA, gl.UNSIGNED_BYTE]]);
    assert.equal(format, 0);
    assert.deepEqual(Array.from(data), [3,2,1].flatMap(row => Array(8).fill(row)));
    assert.deepEqual(state, saved);
    gl.readPixels = () => { throw Error('read failure'); };
    await assert.rejects(readRuneCanvas({gl}, 7, 11, 2, 2), /read failure/);
    assert.deepEqual(state, saved);
    await assert.rejects(readRuneCanvas({gl}, 7, 99, 2, 2), /past/);
});

function mockGPU() {
    globalThis.GPUBufferUsage = {MAP_READ:1, COPY_DST:2};
    globalThis.GPUMapMode = {READ:1};
    const calls = [], map = [];
    const device = {
        limits:{maxBufferSize:1024, maxTextureDimension2D:8192},
        createBuffer({size, usage}) {
            calls.push(['buffer', size, usage]);
            const data = new Uint8Array(size);
            data.fill(9);
            for (let i = 0; i < size / 256; i++) data.fill(i + 13, i * 256, i * 256 + 12);
            return {
                mapAsync:() => new Promise((resolve,reject) => map.push({resolve,reject})),
                getMappedRange:() => data.buffer, unmap:() => calls.push('unmap'), destroy:() => calls.push('destroy')
            };
        },
        createCommandEncoder:() => ({
            copyTextureToBuffer:({origin}, {bytesPerRow}, size) => calls.push(['copy', origin, bytesPerRow, size]),
            finish:() => 42
        }),
        queue:{submit:([id]) => calls.push(['submit',id])}
    };
    const context = {getCurrentTexture:() => ({width:100, height:80, format:'bgra8unorm'})};
    return {renderer:{device, context}, calls, map};
}

test('WebGPU copies before yielding, drops row padding and releases rejected maps', async () => {
    const {renderer, calls, map} = mockGPU();
    const read = readRuneCanvas(renderer, 5, 9, 3, 2);
    assert.deepEqual(calls, [['buffer',512,3], ['copy',[5,9],256,[3,2]], ['submit',42]]);
    map[0].resolve();
    const result = await read;
    assert.equal(result.format, 1);
    assert.deepEqual(Array.from(result.data), [13,14].flatMap(row => Array(12).fill(row)));
    assert.deepEqual(calls.slice(-2), ['unmap','destroy']);
    const failure = readRuneCanvas(renderer, 0, 0, 3, 1);
    map[1].reject(Error('lost'));
    await assert.rejects(failure, /lost/);
    assert.equal(calls.at(-1), 'destroy');
    await assert.rejects(readRuneCanvas(renderer, 0, 0, 3, 10), /limit/);
});

test('isolated completions survive memory growth while loss and disposal retire pending tokens once', async () => {
    const {renderer, map} = mockGPU();
    const memory = new WebAssembly.Memory({initial:1});
    const completed = [];
    let starts = 0, wakes = 0, next = 1;
    const wasm = {
        memory,
        rune_web_enable_captures() { starts++; },
        rune_web_buffer:() => 32,
        rune_web_capture_packet:() => 0,
        rune_web_capture_requests() {
            new Uint32Array(memory.buffer,32,12).set([next++,1,3,3,1,0, next++,2,7,3,2,0]);
            return 2;
        },
        rune_web_capture_result(token, format, n) {
            completed.push([token,format,n]);
            return 1;
        }
    };
    const queue = mountRuneCaptures(wasm, {width:100,height:80}, () => { wakes++; });
    queue.draw(renderer);
    assert.equal(starts, 1);
    memory.grow(1);
    map[1].resolve();
    await new Promise(resolve => setImmediate(resolve));
    queue.lost();
    map[0].resolve();
    queue.draw(renderer);
    queue.dispose();
    map[2].resolve();
    map[3].resolve();
    await new Promise(resolve => setImmediate(resolve));
    assert.deepEqual(completed, [[2,1,24],[1,-2,0]]);
    assert.equal(wakes, 2);
    assert.equal(mountRuneCaptures({}, {}, () => {}), null);
});
