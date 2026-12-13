import test from 'node:test';
import assert from 'node:assert/strict';
import { groupBlurPlan, workTargetSize } from '../../Sources/Rune/Resources/Web/rune-blur-kernel.mjs';
import { RuneWebBlur } from '../../Sources/Rune/Resources/Web/rune-webgl-blur.mjs';
import { blurGroup } from '../../Sources/Rune/Resources/Web/rune-webgpu-filters.mjs';

test('Gaussian scratch grows per axis, keeps a warm fit and gives oversized textures back', () => {
    const size = (held, w, h) => {
        const have = held && { width: held[0], height: held[1] };
        const { width, height } = workTargetSize(have, w, h, 2816, 1472);
        return [width, height];
    };
    assert.deepEqual(size(null, 348, 180), [384, 192]);
    assert.deepEqual(size([384, 192], 420, 210), [768, 384]);
    assert.deepEqual(size([576, 320], 400, 220), [576, 320]);
    assert.deepEqual(size([1536, 768], 2000, 1000), [2816, 1472]);
    assert.deepEqual(size([2816, 1472], 348, 180), [384, 192]);
    assert.deepEqual(size([64, 512], 256, 64), [256, 64]);
    const plan = groupBlurPlan(449, 147, 12);
    assert.equal(groupBlurPlan(449, 147, 12, plan), plan);
    assert.equal(plan.rw, 113);
    assert.equal(plan.rh, 37);
    assert.notEqual(plan.tx[1], plan.ty[1]);
    assert.equal(groupBlurPlan(1, 1, NaN), null);
});

test('WebGL packs both axes once and drops the second work texture for direct blur', () => {
    const records = [], cleared = [], counts = [], tapBases = [];
    const gl = new Proxy({
        uniform4fv(name, values) { if (name === 'taps') records.push(values.length); },
        uniform1i(name, value) {
            if (name === 'count') counts.push(value);
            if (name === 'base') tapBases.push(value);
        },
        deleteTexture(value) { cleared.push(value); }
    }, { get: (object, key) => object[key] ?? (() => {}) });
    const blur = Object.assign(Object.create(RuneWebBlur.prototype), {
        shader: { program: {}, uniforms: { uTapBase: 'base', uCount: 'count', 'uTaps[0]': 'taps' } },
        scratch: new Map(), driver: {}, gl,
        target(slot, width, height) {
            const target = { texture: slot, fbo: {}, width, height };
            this.scratch.set(slot, target);
            return target;
        }
    });
    function draw(sigma, width = 449, height = 147) {
        const source = { texture: {}, fbo: {}, width, height };
        assert.equal(blur.layer(source, { 18: sigma }, true, [0, 0, width, height]), source);
    }
    draw(12);
    draw(12);
    assert.equal(records.length, 1);
    assert.equal(blur.scratch.get('horizontal').width, 128);
    assert.deepEqual(tapBases, [0, counts[0], 0, counts[0]]);
    draw(3);
    assert.deepEqual(cleared, ['vertical']);
    assert.equal(blur.scratch.size, 1);
    // An extreme aspect ratio can require more than 128 paired taps.
    draw(64, 1, 2);
    assert.ok(records.every(n => n <= 128 * 4));
    assert.deepEqual(tapBases.slice(-2), [0, 0]);
});

test('WebGPU uploads immutable records once and limits every pass to the logical extent', t => {
    const oldUsage = globalThis.GPUBufferUsage;
    globalThis.GPUBufferUsage = { UNIFORM: 1 };
    t.after(() => {
        if (oldUsage) globalThis.GPUBufferUsage = oldUsage;
        else delete globalThis.GPUBufferUsage;
    });
    const records = [], passes = [];
    const frame = {
        device: {
            limits: { minUniformBufferOffsetAlignment: 256 },
            createBuffer({ size }) {
                const data = new ArrayBuffer(size);
                records.push(data);
                return { getMappedRange: () => data, unmap() {}, destroy() {} };
            }
        },
        driver: {}, blurKernels: new Map(), retired: [],
        target(x, y, width, height) { return { x, y, width, height, view: {}, inUse: true }; },
        pass(encoder, label, output, [input, sampler, uniforms], { constants, extent }) {
            assert.equal(label, 'gaussian');
            assert.notEqual(output.view, input);
            passes.push({ output, uniforms, constants, extent });
        }
    };
    const source = frame.target(0, 0, 449, 147);
    assert.equal(blurGroup(frame, null, source, 12, true), source);
    assert.deepEqual(passes.map(p => p.constants.MODE), [2, 0, 0, 3]);
    assert.deepEqual(passes.map(p => p.constants.ADDITIVE), [true, false, false, false]);
    assert.deepEqual(passes.map(p => p.extent), [[113, 37], [113, 37], [113, 37], [449, 147]]);
    assert.deepEqual(passes.map(p => p.output.width), [128, 128, 128, 449]);
    assert.deepEqual(passes.map(p => p.uniforms.offset), [0, 2304, 4608, 6912]);
    assert.deepEqual([...new Float32Array(records[0], 2304, 3)], [113, 37, 0]);
    assert.deepEqual([...new Float32Array(records[0], 4608, 3)], [113, 37, 1]);
    assert.equal(passes[0].output, passes[2].output);
    assert.equal(passes[0].output.inUse, false);
    blurGroup(frame, null, source, 12, false);
    assert.equal(records.length, 1);
    passes.length = 0;
    blurGroup(frame, null, source, 3, true);
    assert.deepEqual(passes.map(p => p.constants.ADDITIVE), [true, false]);
    assert.equal(frame.blurSecondary, null);
    for (let i = 0; i < 20; i++) blurGroup(frame, null, source, 17 + i / 4, true);
    assert.equal(frame.blurKernels.size, 16);
    assert.equal(frame.retired.length, records.length - 16);
});
