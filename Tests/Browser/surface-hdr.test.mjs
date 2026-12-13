import assert from 'node:assert/strict';
import {test} from 'node:test';
import {decodeWebSurfaces} from '../../Sources/Rune/Resources/Web/rune-web-packet.mjs';
import {RuneWebFrameRenderer} from '../../Sources/Rune/Resources/Web/rune-webgl-frame.mjs';
import {RuneWebGPUFrame} from '../../Sources/Rune/Resources/Web/rune-webgpu-layers.mjs';

function record(format, primary, chroma, hdr) {
    const header = hdr ? 264 : 248;
    const bytes = new Uint8Array(header + primary + chroma);
    new Uint32Array(bytes.buffer, 0, 10).set([
        0, 54, 0, 19, 0, 2, 2, (hdr ? 0x80000000 : 0) | format, primary, chroma
    ]);
    new Float32Array(bytes.buffer, 40, 52).set([format, 12, hdr ? 6 : 1, 1], 28);
    if (hdr) new Float32Array(bytes.buffer, 248, 4).set([4, 1, 0.75, 0.5]);
    for (let i = 0; i < primary + chroma; ++i) bytes[header + i] = i;
    return bytes;
}

function unaligned(bytes) {
    const padded = new Uint8Array(1 + bytes.byteLength);
    padded.set(bytes, 1);
    return decodeWebSurfaces(padded.buffer, 1, padded.length, 1)[0];
}

test('surface packets mix original SDR and extended HDR descriptors and reject truncated planes', () => {
    const nv12 = record(1, 4, 2, false), p010 = record(5, 8, 4, true);
    const mixed = new Uint8Array([...nv12, ...p010]);
    const [first, second] = decodeWebSurfaces(mixed.buffer, 0, mixed.length, 2);
    assert.equal(first.hdr, undefined);
    assert.deepEqual([...first.chroma], [4, 5]);
    assert.equal(second.format, 5);
    assert.deepEqual([...second.hdr], [4, 1, 0.75, 0.5]);
    assert.deepEqual([...second.chroma], [8, 9, 10, 11]);
    assert.throws(() => unaligned(p010.subarray(0, 263)), /Truncated/);
    assert.throws(() => unaligned(record(6, 8, 2, true)), /plane dimensions/);
    assert.throws(() => unaligned(record(4, 16, 0, true)), /plane dimensions/);
    assert.throws(() => unaligned(record(7, 0, 0, false)), /dimensions or format/);
});

test('WebGL uploads P010 pairs without precision loss and realigns half-float sources', () => {
    const writes = [];
    const driver = Object.create(RuneWebFrameRenderer.prototype);
    Object.assign(driver, {driver: {maxSize: 8}, images: new Map(), surface: {}, gl: {
        createTexture: () => ({}), activeTexture() {}, bindTexture() {}, texParameteri() {},
        RG8: 1, RG: 2, RGBA8: 3, RGBA: 4, RGBA16F: 5, HALF_FLOAT: 6, UNSIGNED_BYTE: 7,
        texImage2D(_target, _level, store, width, height, _border, format, type, data) {
            writes.push({store, width, height, format, type, data});
        }
    }});
    driver.prepareSurface(unaligned(record(5, 8, 4, true)));
    driver.prepareSurface(unaligned(record(4, 32, 0, true)));
    assert.deepEqual(writes.map(w => [w.store, w.width, w.height, w.type]), [
        [1, 2, 2, 7], [3, 1, 1, 7], [5, 2, 2, 6]
    ]);
    assert.deepEqual([...writes[1].data], [8, 9, 10, 11]);
    assert.ok(writes[2].data instanceof Uint16Array);
    assert.equal(writes[2].data.byteLength, 32);
});

test('WebGPU sends byte pairs and four HDR constants to the surface shader', () => {
    const original = globalThis.GPUTextureUsage;
    globalThis.GPUTextureUsage = {TEXTURE_BINDING: 1, COPY_DST: 2};
    try {
        const writes = [];
        const frame = Object.create(RuneWebGPUFrame.prototype);
        const device = {
            limits: {maxTextureDimension2D: 8},
            createTexture: ({format}) => ({format, createView: () => ({format})}),
            queue: {writeTexture({texture}, bytes, layout) {
                writes.push([texture.format, bytes.byteLength, layout.bytesPerRow]);
            }}
        };
        let uniforms;
        Object.assign(frame, {driver: {sampler: {}}, device, images: new Map(), retired: [], surfaceEpoch: 1,
            uniform(values) { uniforms = values; }, pass() {}});
        const picture = unaligned(record(6, 8, 4, true));
        const resident = frame.prepareSurface(picture);
        frame.drawSurface({}, picture, resident, {target: {width: 2, height: 2, x: 0, y: 0}});
        assert.deepEqual([...uniforms.slice(52)], [4, 1, 0.75, 0.5]);
        frame.prepareSurface(unaligned(record(4, 32, 0, false)));
        assert.deepEqual(writes, [['rg8unorm', 8, 4], ['rgba8unorm', 4, 4], ['rgba16float', 32, 16]]);
    } finally {
        if (original === undefined) delete globalThis.GPUTextureUsage;
        else globalThis.GPUTextureUsage = original;
    }
});

function patchRecord({format = 5, predecessor = 19, revision = 20, regions = [[2, 4, 4, 2], [6, 0, 2, 2]]} = {}) {
    const stride = [4, 1, 1, 4, 8, 2, 2][format];
    const size = regions.reduce((n, r) => n + r[2] * r[3], 0);
    const plane = size * stride, uv = [1, 2, 5, 6].includes(format) ? plane / 2 : 0;
    const header = 260 + 16 * regions.length;
    const bytes = new Uint8Array(header + plane + uv);
    new Uint32Array(bytes.buffer, 0, 10).set([0, 54, 0, revision, 0, 8, 8, format | 0x10000000, plane, uv]);
    new Uint32Array(bytes.buffer, 248, 3 + regions.length * 4).set([predecessor, 0, regions.length, ...regions.flat()]);
    for (let i = header; i < bytes.length; ++i) bytes[i] = i - header;
    return bytes;
}

test('patch wire format carries exact plane lengths, validates chroma alignment and caps cost', () => {
    const patch = unaligned(patchRecord());
    assert.deepEqual(patch.patch, {previous: 19n, regions: [[2, 4, 4, 2], [6, 0, 2, 2]]});
    assert.equal(patch.primary.length, 24);
    assert.equal(patch.chroma.length, 12);
    assert.equal(unaligned(patchRecord({regions: []})).primary.length, 0);
    assert.throws(() => unaligned(patchRecord({predecessor: 20})), /predecessor/);
    assert.throws(() => unaligned(patchRecord({regions: [[1, 0, 2, 2]]})), /bounds/);
    assert.throws(() => unaligned(patchRecord({regions: [[8, 0, 2, 2]]})), /bounds/);
    assert.throws(() => unaligned(patchRecord({regions: [[0, 0, 8, 6]]})), /area/);
    assert.throws(() => unaligned(patchRecord({regions: Array(65).fill([0, 0, 2, 2])})), /length/);
    assert.throws(() => unaligned(patchRecord().subarray(0, 260)), /length/);
    const wrongLength = patchRecord();
    wrongLength[32]--;
    assert.throws(() => unaligned(wrongLength), /plane dimensions/);
});

test('WebGL patches P010 planes separately and rejects a stale predecessor', () => {
    const writes = [];
    const driver = Object.create(RuneWebFrameRenderer.prototype);
    const entry = {revision: 19n, width: 8, height: 8, format: 5, planes: [21, 22]};
    Object.assign(driver, {driver: {maxSize: 8}, images: new Map([[54n, entry]]), surface: {}, gl: {
        activeTexture() {}, bindTexture() {}, RG8: 1, RG: 2, RGBA8: 3, RGBA: 4, RED: 5, UNSIGNED_BYTE: 7,
        texSubImage2D(_target, _level, x, y, width, height, format, _type, data) {
            writes.push([x, y, width, height, format, data.length, data[0]]);
        }
    }});
    driver.prepareSurface(unaligned(patchRecord()));
    assert.deepEqual(writes, [[2, 4, 4, 2, 2, 16, 0], [6, 0, 2, 2, 2, 8, 16],
        [1, 2, 2, 1, 4, 8, 24], [3, 0, 1, 1, 4, 4, 32]]);
    assert.throws(() => driver.prepareSurface(unaligned(patchRecord({revision: 21}))), /predecessor/);
    driver.prepareSurface(unaligned(patchRecord({revision: 21, predecessor: 20, regions: []})));
    assert.equal(writes.length, 4);
    assert.equal(entry.revision, 21n);
});

test('WebGPU patches use tight strides and preserve a repeated placement after the first write', () => {
    const writes = [];
    const frame = Object.create(RuneWebGPUFrame.prototype);
    const entry = {revision: 19n, width: 8, height: 8, format: 5, textures: [21, 22], views: [{}], epoch: 1};
    Object.assign(frame, {driver: {}, images: new Map([[54n, entry]]), retired: [], surfaceEpoch: 2,
        device: {limits: {maxTextureDimension2D: 8}, queue: {
            writeTexture({texture, origin}, _bytes, {offset, bytesPerRow}, size) {
                writes.push([texture, ...origin, ...size, offset, bytesPerRow]);
            }
        }}});
    frame.prepareSurface(unaligned(patchRecord()));
    frame.prepareSurface(unaligned(patchRecord()));
    assert.deepEqual(writes, [[21, 2, 4, 4, 2, 0, 8], [21, 6, 0, 2, 2, 16, 4],
        [22, 1, 2, 2, 1, 0, 8], [22, 3, 0, 1, 1, 8, 4]]);
    frame.surfaceEpoch++;
    assert.throws(() => frame.prepareSurface(unaligned(patchRecord({revision: 21}))), /predecessor/);
    assert.deepEqual(frame.retired, []);
});
