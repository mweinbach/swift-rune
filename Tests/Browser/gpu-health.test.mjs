import assert from 'node:assert/strict';
import test from 'node:test';
import { acquireCanvasTexture, SurfaceAcquisitionError, SurfaceConfigurationError, compilePipeline, gpuSummary, isSoftwareAdapter, isSoftwareRenderer, recoveryDelay, scopedGPU,
    restoreGPU, watchGPU, webStart } from '../../Sources/Rune/Resources/Web/rune-webgpu-health.mjs';

test('surface acquisition retries one invalid state with the last accepted configuration', () => {
    const invalid = new DOMException('Unconfigured canvas', 'InvalidStateError');
    const config = {}, texture = {};
    let acquired = 0, configured = 0;
    const context = {
        getCurrentTexture() {
            if (++acquired === 1) throw invalid;
            return texture;
        },
        configure(value) {
            assert.equal(value, config);
            ++configured;
        }
    };
    assert.equal(acquireCanvasTexture(context, config), texture);
    assert.equal(acquireCanvasTexture(context, config), texture);
    assert.equal(acquired, 3);
    assert.equal(configured, 1);

    context.getCurrentTexture = () => { throw invalid; };
    assert.throws(() => acquireCanvasTexture(context, config),
        e => e instanceof SurfaceAcquisitionError && e.cause === invalid && e.message === 'WebGPU canvas acquisition failed');
    assert.equal(configured, 2);
    assert.throws(() => acquireCanvasTexture(context, null), e => e === invalid);
    const fatal = new Error('Lost device');
    context.getCurrentTexture = () => { throw fatal; };
    assert.throws(() => acquireCanvasTexture(context, config), e => e === fatal);
    assert.equal(configured, 2);

    context.getCurrentTexture = () => { throw invalid; };
    context.configure = () => { throw fatal; };
    assert.throws(() => acquireCanvasTexture(context, config),
        e => e instanceof SurfaceConfigurationError && e.cause === fatal && e.message === fatal.message);
});

test('CPU-only also works inline and honors both app and JavaScript overrides', () => {
    assert.equal(webStart({}, true), 'auto');
    assert.equal(webStart({cpuFirst:'gpu'}, true), 'gpu');
    assert.equal(webStart({cpuFirst:'auto'}, true, ' PREFER-GPU '), 'gpu');
    assert.equal(webStart({cpuFirst:'gpu'}, false), 'off');
    assert.equal(webStart({cpuFirst:'gpu'}, true, 'only'), 'only');
    assert.equal(webStart({cpuFirst:'only'}, true), 'only');
    assert.equal(webStart({cpuFirst:'off'}, true, 'auto'), 'auto');
    assert.equal(webStart({cpuFirst:'only'}, true, '0'), 'off');
    assert.equal(webStart({cpuFirst:'only'}, true, 'unknown'), 'only');
    for (const config of [{webDocument:true}, {gpuLossPolicy:'terminal'}]) {
        assert.equal(webStart(config, true, 'only'), 'off');
        assert.equal(webStart({...config, cpuFirst:'only'}, false), 'off');
    }
    for (const config of [{canvasId:'inline'}, {canvasId:'inline', fullViewport:true, fitContentHeight:true}]) {
        for (const full of [false, true]) {
            assert.equal(webStart({...config, cpuFirst:'only'}, full), 'only');
            assert.equal(webStart({...config, cpuFirst:'auto'}, full, ' ONLY '), 'only');
            for (const mode of ['off', 'gpu', 'auto']) {
                assert.equal(webStart({...config, cpuFirst:'only'}, full, mode), 'off');
                assert.equal(webStart({...config, cpuFirst:mode}, full), 'off');
            }
        }
    }
    assert.equal(webStart({canvasId:'window', fullViewport:true}, true, 'only'), 'only');
    assert.equal(webStart({}, false, 'only'), 'only');
});

test('WebGPU and WebGL identify the same software renderers', () => {
    for (const renderer of ['SwiftShader', 'LLVMpipe', 'lavapipe', 'Mesa Offscreen', 'Microsoft Basic Render Driver',
        'software rasterizer']) {
        assert.ok(isSoftwareAdapter({info: {architecture:renderer}}));
        assert.ok(isSoftwareAdapter({}, {adapterInfo: {description:renderer}}));
        assert.ok(isSoftwareRenderer({renderer:'ANGLE (' + renderer + ')'}));
    }
    assert.ok(!isSoftwareRenderer({renderer:'Intel Iris'}));
    assert.ok(isSoftwareAdapter({isFallbackAdapter:true}));
});

test('lost-device replacement backs off twice and stops on the third loss', () => {
    const next = recoveryDelay();
    assert.deepEqual([0, 100, 300, 900300].map(next), [100, 200, null, null]);
});

test('each five-minute interval forgives one loss since the last failure', () => {
    assert.deepEqual([0, 100, 300099].map(recoveryDelay()), [100, 200, null]);
    assert.deepEqual([0, 100, 300100].map(recoveryDelay()), [100, 200, 200]);
    assert.deepEqual([0, 100, 600100].map(recoveryDelay()), [100, 200, 100]);
});

function mockDevice() {
    const device = new EventTarget();
    device.lost = new Promise(resolve => { device.lose = resolve; });
    device.adapterInfo = {vendor: 'test vendor', architecture: 'test chip', isFallbackAdapter: true};
    device.limits = {maxTextureDimension2D: 8192};
    return device;
}

test('each WebGPU device reports four distinct errors, mutes on the fifth and reports unexpected loss', async () => {
    const device = mockDevice(), lines = [], reasons = [];
    const summary = gpuSummary(device);
    const stop = watchGPU(device, summary, r => reasons.push(r), s => lines.push(s));
    function emit(message) {
        const event = new Event('uncapturederror', {cancelable: true});
        event.error = Error(message);
        device.dispatchEvent(event);
        return event.defaultPrevented;
    }
    assert.equal(emit('first'), true);
    device.onuncapturederror = () => { throw new Error('foreign callback'); };
    restoreGPU(device);
    assert.equal(device.onuncapturederror, null);
    emit('first');
    for (const msg of ['two', 'three', 'four', 'five', 'six']) emit(msg);
    assert.equal(lines.length, 5);
    assert.match(lines[0], /test vendor, test chip, fallback adapter, max texture 8192/);
    assert.match(lines[4], /further GPU errors/);
    device.lose({reason: 'unknown', message: 'unplugged'});
    await device.lost;
    assert.match(reasons[0], /unknown: unplugged, on test vendor/);
    stop();
    assert.equal(emit('after disposal'), false);
    for (const intentional of [true, false]) {
        const other = mockDevice();
        const end = watchGPU(other, '', r => reasons.push(r));
        if (!intentional) end();
        other.lose({reason: intentional ? 'destroyed' : 'unknown', message: ''});
        await other.lost;
        end();
    }
    assert.equal(reasons.length, 1);
});

test('WebGPU scopes pop in stack order on success and failure, surfacing internal errors', async () => {
    const pushed = [], popped = [];
    let caught;
    const device = {pushErrorScope: filter => pushed.push(filter), popErrorScope() {
        const filter = pushed.pop();
        popped.push(filter);
        return Promise.resolve(filter === 'internal' ? caught : null);
    }};
    assert.equal(await scopedGPU(device, () => 42), 42);
    caught = Error('shader cache invalid');
    await assert.rejects(scopedGPU(device, () => 0), /shader cache invalid/);
    caught = null;
    await assert.rejects(scopedGPU(device, () => { throw Error('startup'); }), /startup/);
    assert.deepEqual(popped, Array(3).fill(['internal','out-of-memory','validation']).flat());
});

test('WebGPU prioritizes memory exhaustion and drains every scope on an asynchronous failure', async () => {
    const stack = [], popped = [];
    const device = {
        pushErrorScope(kind) { stack.push(kind); },
        popErrorScope() {
            const kind = stack.pop();
            popped.push(kind);
            return Promise.resolve().then(() => {
                assert.equal(stack.length, 0, 'all scopes pop before any result is observed');
                return Error(kind);
            });
        },
    };
    await assert.rejects(scopedGPU(device, async () => {
        await Promise.resolve();
        throw Error('operation failed');
    }), /out-of-memory/);
    assert.deepEqual(popped, ['internal', 'out-of-memory', 'validation']);
});

test('WebGPU warms async pipelines when available and can start on older sync-only devices', async () => {
    const seen = [];
    const device = {createRenderPipeline: n => seen.push('sync ' + n),
        createRenderPipelineAsync: n => Promise.resolve(seen.push('async ' + n))};
    await compilePipeline(device, 'first');
    delete device.createRenderPipelineAsync;
    await compilePipeline(device, 'second');
    assert.deepEqual(seen, ['async first','sync second']);
});
