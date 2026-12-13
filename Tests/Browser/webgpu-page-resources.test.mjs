import assert from 'node:assert/strict';
import test from 'node:test';
import { RuneWebGPU } from '../../Sources/Rune/Resources/Web/rune-webgpu.mjs';

// GPU allocation failure is driver-dependent. Exercise the transaction before any queue
// writes, including destruction of textures allocated earlier in the rejected transaction.
test('WebGPU atlas pages keep resident textures across patch, resize failure, and truncation', () => {
    const previous = globalThis.GPUTextureUsage;
    globalThis.GPUTextureUsage ??= { TEXTURE_BINDING: 4, COPY_DST: 2 };
    try {
        const allocated = [], writes = [];
        let failureWidth;
        const driver = Object.create(RuneWebGPU.prototype);
        driver.imagePages = [];
        driver.glyphPages = [];
        driver.device = {
            createTexture(descriptor) {
                if (descriptor.size[0] === failureWidth) throw Error('Allocation failed');
                const texture = { descriptor, destroyed: false, createView: ({format = descriptor.format} = {}) => ({format}),
                    destroy() { this.destroyed = true; } };
                allocated.push(texture);
                return texture;
            },
            queue: { writeTexture(...args) { writes.push(args); } }
        };
        const full = (width, channels = 4) => ({ x: 0, y: 0, width, height: 1, full: true,
            data: new Uint8Array(width * channels) });
        const page = (width, update = null) => ({ width, height: width ? 1 : 0, update });
        const sync = (imagePages, glyphs = null, secondary = []) => driver.syncAtlases({ glyphPages: [page(1, glyphs), ...secondary], imagePages });
        sync([page(2, full(2)), page(0), page(3, full(3))], full(1, 1));
        const [glyph, image0, image2] = allocated;
        assert.equal(writes.length, 3);
        sync([page(2), page(0), page(3)]);
        assert.equal(writes.length, 3);
        const patch = { x: 1, y: 0, width: 1, height: 1, full: false, data: new Uint8Array([1, 2, 3, 4]) };
        sync([page(2), page(0), page(3, patch)]);
        assert.equal(allocated.length, 3);
        assert.equal(writes.length, 4);
        assert.deepEqual(writes.at(-1), [{ texture: image2, origin: [1, 0] }, patch.data, { bytesPerRow: 4 }, [1, 1]]);

        failureWidth = 6;
        assert.throws(() => sync([page(4, full(4)), page(6, full(6))]), /Allocation failed/);
        assert.equal(writes.length, 4);
        assert.equal(allocated.at(-1).destroyed, true);
        assert.equal(driver.imagePages[0].texture, image0);
        assert.equal(driver.imagePages[2].texture, image2);
        assert.equal(image0.destroyed || image2.destroyed, false);
        assert.throws(() => sync([page(2, patch), page(0), page(5)]), /Missing full/);
        assert.equal(writes.length, 4);

        sync([page(2)]);
        assert.equal(driver.imagePages.length, 1);
        assert.equal(image2.destroyed, true);
        assert.equal(image0.destroyed || glyph.destroyed, false);

        sync([page(2)], null, [page(3, full(3, 1))]);
        const mask = driver.glyphPages[1].texture;
        assert.equal(mask.descriptor.format, 'r8unorm');
        assert.deepEqual(mask.descriptor.viewFormats, []);
        assert.deepEqual(image0.descriptor.viewFormats, ['rgba8unorm']);
        assert.equal(driver.imagePages[0].plainView.format, 'rgba8unorm');
        assert.equal(driver.imagePages[0].view.format, 'rgba8unorm-srgb');
        const glyphPatch = { x: 2, y: 0, width: 1, height: 1, full: false, data: new Uint8Array([128]) };
        const count = writes.length;
        assert.throws(() => sync([page(6, full(6))], null, [page(3, glyphPatch)]), /Allocation failed/);
        assert.equal(writes.length, count);
        sync([page(2)], null, [page(3, glyphPatch)]);
        assert.deepEqual(writes.at(-1), [{ texture: mask, origin: [2, 0] }, glyphPatch.data, { bytesPerRow: 1 }, [1, 1]]);
        sync([page(2)]);
        assert.equal(mask.destroyed, true);
        assert.equal(image0.destroyed || glyph.destroyed, false);
    } finally {
        if (previous === undefined) delete globalThis.GPUTextureUsage;
        else globalThis.GPUTextureUsage = previous;
    }
});

test('compact glyphs share asynchronously prepared layouts across canvases', async () => {
    const previous = globalThis.GPUShaderStage;
    globalThis.GPUShaderStage ??= { VERTEX: 1, FRAGMENT: 2 };
    try {
        const driver = Object.create(RuneWebGPU.prototype);
        const device = {
            limits: { minUniformBufferOffsetAlignment: 512, maxUniformBufferBindingSize: 16384 },
            createShaderModule: descriptor => descriptor,
            createBindGroupLayout: descriptor => descriptor,
            createPipelineLayout: descriptor => descriptor,
            createRenderPipeline() { assert.fail('synchronous pipeline creation'); },
            createRenderPipelineAsync: async descriptor => descriptor
        };
        Object.assign(driver, {device, format: 'bgra8unorm', srgbFormat: 'bgra8unorm-srgb', layerFormat: 'rgba16float'});
        const prepared = await driver.compileFramePrograms('', false);
        assert.equal(prepared.pipelines.size, 12);
        assert.deepEqual(prepared.layout.entries.map(x => x.binding), [0, 1, 2, 3, 4, 6]);
        assert.equal(prepared.layout.entries[1].texture.sampleType, 'unfilterable-float');
        assert.equal(prepared.layout.entries.find(x => x.binding === 4).sampler.type, 'filtering');
        assert.ok(prepared.layout.entries.find(x => x.binding === 6).texture);
        assert.equal(prepared.styleLayout.entries[0].buffer.hasDynamicOffset, true);
        for (const format of [driver.format, driver.srgbFormat, driver.layerFormat]) {
            for (const additive of [false, true]) {
                const pipeline = RuneWebGPU.prototype.compactPipeline.call(prepared, format, additive);
                assert.equal(pipeline.vertex.entryPoint, 'vs_glyph_compact');
                assert.equal(pipeline.layout.bindGroupLayouts[0], prepared.layout);
                assert.equal(pipeline.layout.bindGroupLayouts[1], prepared.styleLayout);
            }
        }
        const outline = await driver.compileFramePrograms('', true);
        assert.equal(outline.styleLayout, null);
        assert.deepEqual(outline.layout.entries.map(x => x.binding), [0, 1, 2, 3, 4, 5, 6]);
        assert.equal(outline.layout.entries[5].texture.sampleType, 'uint');
        assert.equal(outline.pipelines.size, 6);

        device.limits.minUniformBufferOffsetAlignment = 8192;
        const unsupported = await driver.compileFramePrograms('', false);
        assert.equal(unsupported.styleLayout, null);
        assert.equal(unsupported.pipelines.size, 6);
    } finally {
        if (previous === undefined) delete globalThis.GPUShaderStage;
        else globalThis.GPUShaderStage = previous;
    }
});
