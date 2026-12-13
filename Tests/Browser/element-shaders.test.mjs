import test from 'node:test';
import assert from 'node:assert/strict';
import {decodeRuneScene} from '../../Sources/Rune/Resources/Web/rune-web-packet.mjs';
import {elementShaderUniforms, WebGPUElementShaders, WebGLElementShaders}
    from '../../Sources/Rune/Resources/Web/rune-element-shaders.mjs';
import {shaderScene} from './element-shader-scene.mjs';

const decode = bytes => decodeRuneScene(bytes.buffer, bytes.byteOffset, bytes.length, 4096);

test('shader definitions and placements survive WASM packet reuse and origin changes', () => {
    const {bytes} = shaderScene();
    const shared = new Uint8Array(new SharedArrayBuffer(bytes.length + 12), 12);
    shared.set(bytes);
    const scene = decode(shared);
    assert.deepEqual([...scene.glyphs.data, ...scene.images.data], [1, 2, 3, 4, 5]);
    shared.fill(0);
    const [a, b] = [...scene.elementShaders.values()];
    assert.equal(a.spec, b.spec);
    assert.equal(a.spec.entry, 'shade');
    assert.match(a.spec.glsl, /β/);
    assert.match(a.spec.wgsl, /β/);
    const first = elementShaderUniforms(b, {x: 19, y: 1, width: 10, height: 14});
    const next = elementShaderUniforms(b, {x: 22, y: 4, width: 6, height: 10});
    assert.deepEqual([...new Float32Array(first.buffer).slice(4, 10)], [-1, -1, 10, 14, 2, 4]);
    assert.deepEqual([...new Float32Array(next.buffer).slice(4, 10)], [2, 2, 6, 10, 2, 4]);
    assert.deepEqual([...next.slice(10, 12)], [1, 1]);
    assert.equal(new Float32Array(first.buffer)[12], 0.75);
    assert.equal(new Float32Array(a.words.buffer)[12], 0.25);
    assert.equal(new Float32Array(b.words.buffer)[4], -20);
});

test('packet reader bounds all lengths, tags, definitions and scalar counts', () => {
    const {bytes, header, uniforms} = shaderScene();
    for (const stop of [header, header + 6, header + 21, uniforms, bytes.length - 6]) {
        assert.throws(() => decode(bytes.subarray(0, stop)), /element shader/);
    }
    for (const [index, value] of [[header, 0], [header, 3], [header + 4, 20],
        [header + 16, 0], [header + 20, 0xffffffff], [header + 24, 0xffffffff],
        [uniforms, 1], [uniforms + 4, 2], [uniforms + 312, 0],
        [uniforms + 48, 65], [uniforms + 52, 0], [56 + 19 * 4, 0]]) {
        const bad = bytes.slice();
        new DataView(bad.buffer).setUint32(index, value, true);
        assert.throws(() => decode(bad), /element shader/);
    }
    const invalid = bytes.slice();
    invalid[header + 28] = 255;
    assert.throws(() => decode(invalid), /encoded data/);
    const untranslatable = decode(shaderScene({glslSource: ''}).bytes);
    assert.equal(untranslatable.elementShaders.get(0).spec.glsl, '');
});

function fakeDevice(outcome) {
    globalThis.GPUShaderStage = {VERTEX: 1, FRAGMENT: 2};
    return {
        compiles: 0, depth: 0, pushErrorScope() { this.depth++; },
        popErrorScope() { this.depth--; return Promise.resolve(null); },
        createShaderModule({code}) { return {code}; },
        createBindGroupLayout(layout) { return layout; },
        createPipelineLayout(layout) { return layout; },
        createRenderPipelineAsync(descriptor) {
            this.compiles++;
            assert.equal(descriptor.vertex.entryPoint, 'rune_vs_main');
            assert.equal(descriptor.fragment.entryPoint, 'shade');
            const entries = descriptor.layout.bindGroupLayouts[0].entries;
            assert.equal(entries[2].buffer.minBindingSize, 304);
            return outcome();
        }
    };
}

const spec = decode(shaderScene().bytes).elementShaders.get(0).spec;

test('WebGPU shares one checking pipeline while each active canvas owns its wake', async () => {
    let done;
    const device = fakeDevice(() => new Promise(resolve => { done = resolve; }));
    const a = {device, wakes: 0, onElementShaderSettled() { this.wakes++; }};
    const b = {...a}, closed = {...a};
    const caches = [a, b, closed].map(driver => new WebGPUElementShaders(driver));
    const group = {shader: {spec}, target: {format: 'rgba16float'}};
    for (const cache of caches) {
        assert.equal(cache.run(null, null, group), group.target);
        assert.ok(group.pending);
        cache.run(null, null, group);
        assert.equal(device.depth, 0);
    }
    caches[2].dispose();
    assert.equal(device.compiles, 1);
    done({pipeline: 42});
    await Promise.all(caches.map(cache => cache.wait()));
    assert.deepEqual([a.wakes, b.wakes, closed.wakes], [1, 1, 0]);
    assert.equal(caches[0].request(spec, 'rgba16float').ready.pipeline, 42);
    assert.equal(caches[1].request({...spec, wgsl: 'collision'}, 'rgba16float'), null);
    assert.equal(device.compiles, 1);
    for (const cache of caches) cache.dispose();
});

test('broken programs stay unshaded after validation and do not restart a demand loop', async t => {
    const warn = t.mock.method(console, 'warn', () => {});
    const device = fakeDevice(() => Promise.reject(new Error('invalid WGSL')));
    const shaders = new WebGPUElementShaders({device});
    const placement = {shader: {spec}, target: {format: 'rgba8unorm'}};
    const first = {...placement};
    assert.equal(shaders.run(null, null, first), placement.target);
    assert.ok(first.pending);
    await shaders.wait();
    assert.equal(shaders.run(null, null, placement), placement.target);
    assert.equal(placement.pending, undefined);
    assert.equal(device.compiles, 1);
    assert.equal(warn.mock.callCount(), 1);
    shaders.dispose();
});

test('WebGL LRU pins this frame, deletes retired programs, and tolerates omitted translations', () => {
    let compiles = 0, deletes = 0;
    const gl = {getExtension: () => null, INVALID_INDEX: 0xffffffff, getUniformBlockIndex: () => 0xffffffff,
        deleteProgram: () => deletes++};
    const cache = new WebGLElementShaders({gl}, '', () => ++compiles, (_, number) => ({program: number}));
    for (let key = 0; key < 64; ++key) assert.ok(cache.request({...spec, key}, 1).ready);
    assert.equal(cache.request({...spec, key: 64}, 1), null);
    cache.beginFrame();
    const kept = cache.request({...spec, key: 0}, 1);
    cache.request({...spec, key: 64}, 1);
    assert.equal(deletes, 1);
    assert.equal(compiles, 65);
    assert.equal(kept, cache.request({...spec, key: 0}, 1));
    assert.equal(cache.request({...spec, key: 65, glsl: ''}, 1).ready, null);
    cache.dispose();
    assert.equal(compiles, deletes);
});

test('standalone prewarm sources compile once and reuse the visible pipeline', async () => {
    const {bytes, header, uniforms} = shaderScene();
    const source = bytes.subarray(header + 8, uniforms);
    const packet = new Uint8Array(56 + 4 + source.length + 5);
    packet.set(bytes.subarray(0, 56));
    const view = new DataView(packet.buffer);
    view.setUint32(12, 4096 | 7, true);
    view.setUint32(16, 0, true);
    view.setUint32(56, 1, true);
    packet.set(source, 60);
    packet.set(bytes.subarray(-5), 60 + source.length);
    const scene = decode(packet);
    assert.equal(scene.elementShaders, undefined);
    assert.deepEqual(scene.prewarmShaders, [spec]);
    assert.deepEqual([...scene.glyphs.data, ...scene.images.data], [1, 2, 3, 4, 5]);
    for (const n of [0, 65, 0xffffffff]) {
        view.setUint32(56, n, true);
        assert.throws(() => decode(packet), /shader prewarm count/);
    }
    view.setUint32(56, 1, true);
    assert.throws(() => decode(packet.subarray(0, 57)), /shader prewarm header/);
    assert.throws(() => decode(packet.subarray(0, 99)), /shader source/);
    packet.fill(0);

    let wakes = 0;
    const device = fakeDevice(() => Promise.resolve({pipeline: 7}));
    const gpu = new WebGPUElementShaders({device, onElementShaderSettled() { wakes++; }});
    gpu.prewarm(scene.prewarmShaders, 'rgba16float');
    await gpu.wait();
    assert.equal(wakes, 1);
    gpu.beginFrame();
    assert.equal(gpu.request(spec, 'rgba16float').ready.pipeline, 7);
    assert.equal(device.compiles, 1);
    gpu.dispose();

    let compiles = 0;
    const gl = {getExtension: () => null, INVALID_INDEX: 0xffffffff, getUniformBlockIndex: () => 0xffffffff,
        deleteProgram() {}};
    const webgl = new WebGLElementShaders({gl}, '', () => ++compiles, (_, program) => ({program}));
    webgl.prewarm(scene.prewarmShaders, 1);
    webgl.beginFrame();
    assert.equal(webgl.request(spec, 1).ready.program, 1);
    assert.equal(compiles, 1);
    webgl.dispose();
});

test('four auxiliary sampler slots and hidden pending mode survive packet reuse', async () => {
    const {textureScene} = await import('./element-shader-scene.mjs');
    const {bytes, uniforms} = textureScene();
    const decoded = decode(bytes);
    assert.equal(decoded.images.width, 4);
    const [first, second] = [...decoded.elementShaders.values()];
    assert.equal(first.words.length, 124);
    assert.equal(first.pending, 1);
    assert.deepEqual([...second.pages], [0, 0, 0, 0xffffffff]);
    const target = {x: 12, y: 5, width: 8, height: 12};
    const data = elementShaderUniforms(second, target, [{width: 4}]);
    assert.equal(data.length, 124);
    assert.ok(data.slice(112).every(x => x === 0));
    assert.equal(data[76 + 10], 4);
    const folded = elementShaderUniforms(first, target, [{width: 4, folded: true}]);
    assert.equal(folded[76 + 11], 4);
    assert.equal(folded[76 + 10], 4);
    const linear = {...first, words: first.words.slice()};
    linear.words[76 + 10] = 4 | 16;
    assert.equal(elementShaderUniforms(linear, target, [{}])[76 + 10], 4 | 16);
    assert.equal(elementShaderUniforms(linear, target, [])[76 + 10], 0);
    new DataView(bytes.buffer).setUint32(uniforms + 126 * 4, 7, true);
    assert.throws(() => decode(bytes), /pending mode/);
    bytes.fill(0);
    assert.equal(first.words[76 + 10], 4);
});
