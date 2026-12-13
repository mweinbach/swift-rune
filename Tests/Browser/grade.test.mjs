import assert from 'node:assert/strict';
import {test} from 'node:test';
import {readFile} from 'node:fs/promises';
import {RuneWebGrade} from '../../Sources/Rune/Resources/Web/rune-web-grade.mjs';

const sources = {};
for (const family of ['single', 'dual', 'lut', 'external']) {
    const url = new URL('../../Sources/Rune/Resources/Web/rune-grade-' + family + '.wgsl', import.meta.url);
    sources[family] = await readFile(url, 'utf8');
}

test('grading shader source hashes and entry points match Swift pipeline keys', () => {
    const hashes = {
        single: 0x936c9dbfdc1441d3n, dual: 0x9b3ebe69babac714n,
        lut: 0xa80bf73002c57700n, external: 0x03eeb874a0dceea7n,
    };
    for (const [family, source] of Object.entries(sources)) {
        let hash = 0xcbf29ce484222325n;
        for (const b of new TextEncoder().encode(source)) {
            hash = BigInt.asUintN(64, (hash ^ BigInt(b)) * 0x100000001b3n);
        }
        assert.equal(hash, hashes[family]);
        assert.match(source, /@vertex fn vs_main/);
    }
    assert.match(sources.external, /textureSampleBaseClampToEdge/);
    assert.match(sources.lut, /@fragment fn fs_lut_tetrahedral/);
});

const pass = (entry, value = 0) => ({entry, uniforms: [value, ...Array(19).fill(0)]});
const plan = passes => ({version: 1, width: 16, height: 8, bypassed: false, usesSecondary: false, passes, luts: {}});
const resources = {primary: {view: 'source'}, secondary: {view: 'second'}, output: 'out', outputFormat: 'rgba16float'};

function harness(options = {}) {
    globalThis.GPUShaderStage ??= {FRAGMENT: 2};
    globalThis.GPUTextureUsage ??= {TEXTURE_BINDING: 4, RENDER_ATTACHMENT: 16, COPY_DST: 2};
    globalThis.GPUBufferUsage ??= {UNIFORM: 64};
    let n = 0;
    const calls = [], uploads = [], destroyed = [];
    const device = {
        queue: {
            submit(commands) { calls.push(['submit', commands.length]); },
            writeTexture(...args) { uploads.push(args); },
        },
        limits: {minUniformBufferOffsetAlignment: 256, maxTextureDimension2D: 8192, maxBufferSize: 65536},
        importExternalTexture({source}) { calls.push(['import', source.id]); return source.id; },
        createBuffer({size}) {
            const bytes = new ArrayBuffer(size);
            return {getMappedRange: () => bytes, unmap() {}, bytes, destroy() { destroyed.push('uniform'); }};
        },
        createTexture(descriptor) {
            const name = ++n;
            return {descriptor, createView: () => name, destroy() { destroyed.push(name); }};
        },
        createShaderModule: module => module,
        createSampler: () => 'sampler',
        createBindGroupLayout: layout => layout,
        createPipelineLayout: layout => layout,
        createRenderPipeline: pipeline => pipeline,
        createBindGroup({entries, layout}) { assert.equal(entries.length, layout.entries.length); return entries; },
        createCommandEncoder() {
            return {
                beginRenderPass({label, colorAttachments}) {
                    const op = [label, colorAttachments[0].view];
                    return {
                        setPipeline(p) { assert.equal(p.fragment.entryPoint, label); },
                        setBindGroup(index, entries) {
                            const {buffer, offset} = entries[0].resource;
                            assert.equal(offset % 256, 0);
                            op.push(new Uint32Array(buffer.bytes, offset, 20)[0]);
                            for (const item of entries.slice(1)) op.push(item.resource);
                        },
                        draw(count) { assert.equal(count, 3); },
                        end() { calls.push(op); },
                    };
                },
                finish() { return {}; },
            };
        },
    };
    return {runner: new RuneWebGrade(device, sources, options), calls, uploads, destroyed, device};
}

test('plan preserves pass offsets and reuses bounded ping-pong targets without recompiling', () => {
    const {runner, calls} = harness();
    const packet = plan([pass('fs_primary', 1), pass('fs_blur', 2), pass('fs_blur', 3), pass('fs_wipe', 4)]);
    packet.usesSecondary = true;
    const r1 = runner.run(new TextEncoder().encode(JSON.stringify(packet)), resources);
    assert.deepEqual(calls, [
        ['fs_primary', 1, 1, 'source', 'sampler'],
        ['fs_blur', 2, 2, 1, 'sampler'],
        ['fs_blur', 1, 3, 2, 'sampler'],
        ['fs_wipe', 'out', 4, 1, 'second', 'sampler'],
        ['submit', 1],
    ]);
    assert.equal(r1.poolStats.idleBytes, 16 * 8 * 8 * 2);
    assert.equal(r1.poolStats.inUseBytes, 0);
    assert.equal(r1.pipelineStats.compiles, 3);
    packet.passes[0].uniforms[0] = 7;
    const r2 = runner.run(packet, resources);
    assert.equal(r2.pipelineStats.compiles, 3);
    assert.equal(r2.poolStats.cacheHits, 2);
    assert.equal(r2.poolStats.allocations, 2);
    runner.setPoolBudgetBytes(1024);
    assert.throws(() => runner.run(packet, resources), /budget/);
    assert.equal(runner.poolStats.inUseBytes, 0);
    runner.clearPool();
    assert.equal(runner.poolStats.allocatedBytes, 0);
});

test('same-turn video import resolves the secondary before the primary and submits once', () => {
    const {runner, calls} = harness();
    const packet = {...plan([pass('fs_external'), pass('fs_wipe')]), usesSecondary: true,
        secondaryIngest: pass('fs_external')};
    const a = {readyState: 1, id: 'a'}, b = {readyState: 2, id: 'b'};
    const run = () => runner.runExternalSingleTurn(packet, {primary: a, secondary: b, output: 'target'});
    assert.equal(run(), null);
    assert.equal(calls.length, 0);
    a.readyState = 2;
    const report = run();
    assert.equal(report.passesExecuted, 3);
    assert.deepEqual(calls, [
        ['import', 'a'], ['import', 'b'],
        ['fs_external', 1, 0, 'b', 'sampler'],
        ['fs_external', 2, 0, 'a', 'sampler'],
        ['fs_wipe', 'target', 0, 2, 1, 'sampler'],
        ['submit', 1],
    ]);
});

test('3D LUT uploads stay resident across variants and invalid bytes never reach WebGPU', () => {
    const {runner, uploads} = harness({maxCachedLUTs: 1});
    const step = {...pass('fs_lut_tetrahedral'), lut: 'abc'};
    const packet = plan([step]);
    packet.luts.abc = {size: 2, format: 'rgba8unorm', bytes: Buffer.alloc(32).toString('base64')};
    runner.run(packet, resources);
    assert.equal(uploads[0][1].length, 32);
    assert.deepEqual(uploads[0][2], {bytesPerRow: 8, rowsPerImage: 2});
    assert.deepEqual(uploads[0][3], [2, 2, 2]);
    packet.luts = {};
    step.entry = 'fs_lut_trilinear';
    runner.run(packet, resources);
    assert.equal(uploads.length, 1);
    step.lut = 'xyz';
    packet.luts.xyz = {size: 2, format: 'rgba16float', bytes: new Uint8Array(32)};
    assert.throws(() => runner.run(packet, resources), /payload/);
    assert.deepEqual(runner.residentLUTs, ['abc']);
    packet.luts.xyz.bytes = new Uint8Array(64);
    runner.run(packet, resources);
    assert.deepEqual(runner.residentLUTs, ['xyz']);
});

test('invalid packets and absent secondary textures fail before submission', () => {
    const {runner, calls} = harness();
    const packet = plan([pass('fs_wipe')]);
    assert.throws(() => runner.run({...packet, width: 0}, resources), /Invalid WebGradePacket/);
    assert.throws(() => runner.run({...packet, usesSecondary: true}, {...resources, secondary: null}), /Missing/);
    packet.passes[0].uniforms = [];
    assert.throws(() => runner.run(packet, resources), /uniform/);
    assert.deepEqual(calls, []);
});

test('Swift WebGradePacket fixture drives the complete eight-pass comparison and custom shader', async () => {
    const packet = JSON.parse(await readFile(new URL('./grade-packet.json', import.meta.url)));
    const {runner, calls} = harness();
    const first = runner.run(packet, resources);
    assert.equal(first.passesExecuted, 8);
    assert.deepEqual(calls.map(op => op[0]), [
        'fs_primary', 'fs_cdl', 'fs_blur', 'fs_blur', 'fs_wipe', 'fs_lut_tetrahedral',
        'fs_lut_trilinear', 'fs_custom', 'submit',
    ]);
    packet.luts = {};
    const second = runner.run(packet, resources);
    assert.equal(second.pipelineStats.compiles, first.pipelineStats.compiles);
    assert.equal(second.poolStats.cacheHits, 2);
    assert.equal(runner.cachedLUTCount, 1);
});


test('grading resources retire once, after all pending encoders reach submit', () => {
    const {runner, device, destroyed} = harness();
    const packet = plan([pass('fs_primary'), pass('fs_blur')]);
    const a = device.createCommandEncoder(), b = device.createCommandEncoder();
    const first = runner.encode(a, packet, resources);
    const second = runner.encode(b, packet, resources);
    runner.clearPool();
    assert.deepEqual(destroyed, []);
    device.queue.submit([a.finish()]);
    first.submitted();
    first.submitted();
    assert.deepEqual(destroyed, ['uniform']);
    device.queue.submit([b.finish()]);
    second.submitted();
    runner.dispose();
    assert.deepEqual(destroyed, ['uniform', 'uniform', 1]);
});

test('failed uniform writes, retired lookup tables and command buffers release their own storage', () => {
    const {runner, destroyed} = harness({maxCachedLUTs: 1});
    assert.throws(() => runner.run(plan([{...pass('fs_blur'), uniforms: []}]), resources), /uniform/);
    assert.deepEqual(destroyed, ['uniform']);
    for (const key of ['one', 'two']) {
        const packet = plan([{...pass('fs_lut_tetrahedral'), lut: key}]);
        packet.luts[key] = {size: 2, format: 'rgba16float', bytes: new Uint8Array(64)};
        runner.run(packet, resources);
    }
    assert.deepEqual(destroyed, ['uniform', 'uniform', 1, 'uniform']);
    runner.dispose();
    runner.dispose();
    assert.deepEqual(destroyed, ['uniform', 'uniform', 1, 'uniform', 2]);
});
