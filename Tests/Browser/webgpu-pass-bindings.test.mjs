import assert from 'node:assert/strict';
import { test } from 'node:test';
import { RuneWebGPU } from '../../Sources/Rune/Resources/Web/rune-webgpu.mjs';
import { compactStyleBlockBytes } from '../../Sources/Rune/Resources/Web/rune-compact-glyphs.mjs';

test('a WebGPU instance pass retains its atlas pair and compact style block until either changes', () => {
    const bindings = [], draws = [], pipelines = [], vertices = [];
    const encoder = {
        beginRenderPass: () => ({
            setBindGroup: (slot, group, offsets) => bindings.push([slot, group, offsets]),
            setPipeline: pipeline => pipelines.push(pipeline),
            setVertexBuffer: (_, buffer) => vertices.push(buffer),
            draw: (_count, length, _vertex, first) => draws.push([first, length]),
            end() {}
        })
    };
    const page = () => ({ view: {} });
    const renderer = Object.assign(Object.create(RuneWebGPU.prototype), {
        width: 64, height: 64, srgbBlend: false, nextUniform: 0,
        uniforms: [{buffer: {}, offset: 32, values: new Float32Array(12)}],
        glyphPages: [page(), page()], imagePages: [page()],
        compactVertices: 'compact vertices', instances: 'wide vertices', styleGroup: {},
        device: {queue: {writeBuffer() {}}, createBindGroup: descriptor => descriptor},
        pipelines: new Map([['rgba80', 'wide']]), compactPipeline: () => 'compact',
        instanceUploads: {
            forEachRun(first, count, run) {
                run(0, 8, 0, 0, 0, 0);
                run(8, 8, 0, 0, 8, 0);
                run(16, 8, 0, 1, 16, 0);
                run(24, 8, 0, 1, 24, 1);
                run(32, 2, 0, 1);
                run(34, 8, 0, 1, 32, 1);
            }
        }
    });
    const target = {view: {}, format: 'rgba8'};
    for (let pass = 0; pass < 2; pass++) {
        renderer.nextUniform = 0;
        renderer.drawInstances(encoder, 0, 42, target, 0, false);
        const atlas = bindings.filter(([slot]) => slot === 0);
        assert.equal(atlas.length, 2);
        assert.notEqual(atlas[0][1], atlas[1][1]);
        const style = bindings.filter(([slot]) => slot === 1);
        assert.deepEqual(style.map(([, , offsets]) => offsets), [[0], [compactStyleBlockBytes]]);
        assert.deepEqual(pipelines, ['compact', 'wide', 'compact']);
        assert.deepEqual(vertices, ['compact vertices', 'wide vertices', 'compact vertices']);
        assert.deepEqual(draws, [[0,8], [8,8], [16,8], [24,8], [32,2], [32,8]]);
        bindings.length = draws.length = pipelines.length = vertices.length = 0;
    }
});
