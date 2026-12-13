import test from 'node:test';
import assert from 'node:assert/strict';
import { replace, setup } from './canvas-host.mjs';
import { RuneWebGPU } from '../../Sources/Rune/Resources/Web/rune-webgpu.mjs';

for (const fitContentHeight of [false, true]) {
    test('CPU-only inline canvas draws in place, fitContentHeight=' + fitContentHeight, async t => {
        const {canvas, doc, mount} = setup(t), calls = [];
        replace(t, globalThis, 'fetch', () => { throw Error('CPU-only startup requested a shader'); });
        canvas.getContext = kind => {
            calls.push(kind);
            return kind === '2d' ? {canvas} : null;
        };
        doc.body.insertBefore = node => {
            calls.push(node.hasAttribute('data-rune-cpu') ? 'underlay' : 'overlay');
            doc.body.append(node);
        };
        await mount({canvasId:'part', fitContentHeight, cpuFirst:'only'}, {
            rune_web_full_window:() => 0,
            rune_web_scene() { calls.push('gpu draw'); return 0; },
            rune_web_frame() { calls.push('cpu draw'); return 0; }
        });
        assert.deepEqual(calls.slice(0, 2), ['2d', 'cpu draw']);
        assert.ok(!calls.includes('underlay'));
        assert.notEqual(canvas.style.opacity, '0');
    });
}

async function canvasGPU(t, {hidden = false, width = 300, height = 180, fitContentHeight = false} = {}) {
    const {doc, win, canvas, mount, flush, resize} = setup(t);
    const trace = [], occlusion = [], maintenance = [];
    let intersection, pendingTrim = 0;
    resize(width, height);
    doc.hidden = hidden;
    doc.visibilityState = hidden ? 'hidden' : 'visible';
    win.IntersectionObserver = class {
        constructor(observer) { intersection = observer; }
        observe() {}
        disconnect() {}
    };
    canvas.getContext = kind => kind === 'webgpu' ? {
        configure() { trace.push('configure'); },
        unconfigure() { trace.push('unconfigure'); }
    } : null;
    const device = Object.assign(new EventTarget(), {
        lost:new Promise(() => {}), limits:{maxTextureDimension2D:8192, maxBufferSize:1 << 25},
        features:new Set(), adapterInfo:{vendor:'Test GPU'},
        createSampler() { return {}; },
        createTexture() { return {createView() { return {}; }, destroy() {}}; },
        queue:{onSubmittedWorkDone:async () => {}},
        pushErrorScope() {}, popErrorScope:async () => null, destroy() {}
    });
    replace(t, navigator, 'gpu', {
        requestAdapter:async () => ({info:device.adapterInfo, limits:device.limits, requestDevice:async () => device}),
        getPreferredCanvasFormat:() => 'bgra8unorm'
    });
    replace(t, globalThis, 'GPUTextureUsage', {TEXTURE_BINDING:4, RENDER_ATTACHMENT:16, COPY_SRC:1, COPY_DST:2});
    replace(t, RuneWebGPU.prototype, 'compilePrograms', async () => ({draw:{}, layers:{}}));
    await mount({canvasId:'part', cpuFirst:'off', fitContentHeight}, {
        rune_web_scene:() => 0,
        rune_web_poll_hidden() { maintenance.push('poll'); pendingTrim = 4; return -1; },
        rune_web_take_gpu_trim() {
            const mode = pendingTrim;
            pendingTrim = 0;
            if (mode) maintenance.push('trim');
            return mode;
        },
        rune_web_occluded(value) { occlusion.push(value); return 0; }
    }, 'webgpu');
    async function observe(...visibilities) {
        intersection(visibilities.map(isIntersecting => ({target:canvas, isIntersecting})));
        await flush();
    }
    async function visibility(hidden) {
        doc.hidden = hidden;
        doc.visibilityState = hidden ? 'hidden' : 'visible';
        doc.dispatchEvent(new Event('visibilitychange'));
        await flush();
    }
    return {trace, occlusion, observe, visibility, maintenance, resize, flush};
}

test('WebGPU releases only covered swap buffers and reconfigures even without app damage', async t => {
    const {trace, occlusion, observe, visibility} = await canvasGPU(t);
    assert.deepEqual(trace, ['configure']);
    await observe(false, true);
    assert.deepEqual(trace, ['configure']);
    await observe(true, false);
    assert.deepEqual(occlusion, [1]);
    assert.deepEqual(trace, ['configure', 'unconfigure']);
    await visibility(true);
    await observe(true);
    assert.deepEqual(trace, ['configure', 'unconfigure']);
    await visibility(false);
    assert.deepEqual(occlusion, [1, 0]);
    assert.deepEqual(trace, ['configure', 'unconfigure', 'configure']);
});

test('initially hidden WebGPU startup defers swap buffers until visible', async t => {
    const {trace, visibility} = await canvasGPU(t, {hidden:true});
    assert.deepEqual(trace, []);
    await visibility(false);
    assert.deepEqual(trace, ['configure']);
});

test('a collapsed WebGPU surface stays dormant through resizes until both dimensions return', async t => {
    const {trace, resize, flush} = await canvasGPU(t, {width:0});
    assert.deepEqual(trace, []);
    resize(140, 0);
    await flush();
    assert.deepEqual(trace, []);
    resize(140, 80);
    await flush();
    assert.deepEqual(trace, ['configure']);
    resize(0, 80);
    await flush();
    assert.deepEqual(trace, ['configure', 'unconfigure']);
});

test('fit-height canvases can measure content at zero initial height', async t => {
    const {trace} = await canvasGPU(t, {height:0, fitContentHeight:true});
    assert.deepEqual(trace, ['configure']);
});

test('covered timer drains pending Swift GPU trims while offscreen', async t => {
    const {observe, maintenance} = await canvasGPU(t);
    await observe(false);
    assert.deepEqual(maintenance, ['poll', 'trim']);
});
