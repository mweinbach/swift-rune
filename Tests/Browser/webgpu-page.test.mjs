import assert from 'node:assert/strict';
import test from 'node:test';
import {acquirePageGPU} from '../../Sources/Rune/Resources/Web/rune-webgpu-page.mjs';

function backend(info = {}) {
    let adapters = 0;
    const devices = [];
    return {
        get adapters() { return adapters; },
        devices,
        async requestAdapter() {
            ++adapters;
            return {info, limits: {maxTextureDimension2D: 8192, maxBufferSize: 32 << 20},
                async requestDevice({requiredLimits}) {
                    assert.deepEqual(requiredLimits, this.limits);
                    const device = new EventTarget();
                    device.lost = new Promise(resolve => {
                        device.lose = (reason = 'unknown') => resolve({reason, message: 'forced loss'});
                    });
                    device.destroyed = 0;
                    device.destroy = () => { ++device.destroyed; device.lose('destroyed'); };
                    devices.push(device);
                    return device;
                }};
        }
    };
}

test('power preference applies to the next device generation and leaves the native default untouched', async () => {
    const api = backend();
    const options = [];
    const original = api.requestAdapter.bind(api);
    api.requestAdapter = (...args) => {
        options.push(args);
        return original(...args);
    };
    const page = {};
    const a = await acquirePageGPU(api, page, {powerPreference: 'high-performance'});
    const b = await acquirePageGPU(api, page, {powerPreference: 'low-power'});
    assert.equal(a.device, b.device);
    a.release();
    b.release();
    const c = await acquirePageGPU(api, {}, {powerPreference: 'low-power'});
    c.release();
    const d = await acquirePageGPU(api, {});
    d.release();
    const e = await acquirePageGPU(api, {}, {powerPreference: 'unsupported'});
    e.release();
    assert.deepEqual(options, [[{powerPreference:'high-performance'}], [{powerPreference:'low-power'}], [], []]);
});

test('the app can request device limits once, including WebIDL getters', async () => {
    const api = backend(), page = {};
    const adapter = await api.requestAdapter();
    const raw = adapter.limits;
    adapter.limits = Object.create({get maxTextureArrayLayers() { return 2048; }});
    Object.assign(adapter.limits, raw);
    const request = adapter.requestDevice.bind({limits: {...raw, maxTextureArrayLayers: 1024}});
    adapter.requestDevice = request;
    api.requestAdapter = async () => adapter;
    let callbacks = 0;
    function deviceLimits(limits) {
        callbacks++;
        assert.deepEqual(limits, {...raw, maxTextureArrayLayers:2048});
        return {maxTextureArrayLayers:1024};
    }
    const a = await acquirePageGPU(api, page, {deviceLimits});
    const b = await acquirePageGPU(api, page, {deviceLimits});
    assert.equal(callbacks, 1);
    a.release();
    b.release();
});

test('one shared generation for racing mounts, isolated across page instances', async () => {
    const api = backend();
    const page = {};
    const [main, child, other] = await Promise.all([acquirePageGPU(api,page), acquirePageGPU(api,page), acquirePageGPU(api,{})]);
    assert.equal(main.device, child.device);
    assert.notEqual(main.device, other.device);
    assert.equal(api.adapters, 2);
    const compile = main.programs(() => Promise.resolve({main:1}));
    assert.equal(child.programs(() => assert.fail()), compile);
    child.release();
    child.release();
    assert.equal(main.device.destroyed, 0);
    const temporary = await acquirePageGPU(api,page);
    assert.equal(temporary.device, main.device);
    main.release();
    assert.equal(main.device.destroyed, 0);
    temporary.release();
    assert.equal(main.device.destroyed, 1);
    assert.equal(other.device.destroyed, 0);
    other.release();
});

test('a stale adapter cannot evict its replacement after loss', async () => {
    const api = backend();
    const page = {};
    const first = await acquirePageGPU(api,page);
    const second = await acquirePageGPU(api,page);
    const lost = [];
    first.watch(reason => lost.push(['a', reason]));
    second.watch(reason => lost.push(['b', reason]));
    first.device.lose();
    await Promise.resolve();
    assert.deepEqual(lost.map(item => item[0]), ['a','b']);
    const next = await acquirePageGPU(api,page);
    assert.notEqual(first.device,next.device);
    first.release();
    second.release();
    const child = await acquirePageGPU(api,page);
    assert.equal(child.device,next.device);
    assert.equal(next.device.destroyed,0);
    child.release();
    next.release();
});

test('a rejected software adapter never opens a device or blocks an explicit mount', async () => {
    const api = backend({isFallbackAdapter: true});
    const page = {};
    await assert.rejects(acquirePageGPU(api, page, {rejectSoftware:true}), /software fallback adapter/);
    assert.equal(api.devices.length,0);
    const lease = await acquirePageGPU(api,page);
    assert.equal(api.devices.length,1);
    await assert.rejects(acquirePageGPU(api,page,{rejectSoftware:true}), /software fallback adapter/);
    assert.equal(lease.device.destroyed,0);
    lease.release();
});

test('concurrent configure operations keep their validation scopes ordered through failure', async () => {
    const api = backend(), page = {};
    const [a,b] = await Promise.all([acquirePageGPU(api,page),acquirePageGPU(api,page)]);
    const log = [];
    const first = a.configure(async () => {
        log.push('a');
        await Promise.resolve();
        log.push('a.end');
        throw Error('lost context');
    });
    const second = b.configure(() => log.push('b'));
    await assert.rejects(first,/lost context/);
    await second;
    assert.deepEqual(log,['a','a.end','b']);
    b.release();
    a.release();
});

test('WebGPU respects mobile alignment and caps startup buffers unless opted in', async () => {
    const MB = 1024 * 1024;
    const base = {maxTextureDimension2D: 4096, minUniformBufferOffsetAlignment: 512,
        minStorageBufferOffsetAlignment: 512};
    const large = {...base, maxBufferSize:4096*MB, maxStorageBufferBindingSize:2048*MB};
    const mobile = {...base, maxBufferSize:128*MB, maxStorageBufferBindingSize:64*MB};
    const capped = {...base, maxBufferSize:256*MB, maxStorageBufferBindingSize:256*MB};
    async function check(limits, expected, deviceLimits) {
        const api = backend();
        const adapter = await api.requestAdapter();
        adapter.limits = limits;
        adapter.requestDevice = adapter.requestDevice.bind({limits:expected});
        api.requestAdapter = async () => adapter;
        (await acquirePageGPU(api, {}, {deviceLimits})).release();
    }
    await check(mobile, mobile);
    await check(large, capped);
    await check(large, large, limits => {
        assert.deepEqual(limits, large);
        return limits;
    });
    await check(mobile, mobile, () => ({maxBufferSize: 4096*MB, minUniformBufferOffsetAlignment: 64}));
    await check(large, capped, () => ({maxStorageBufferBindingSize: 1024*MB}));
});

test('failed page warmup can be retried by another island without reopening the GPU', async () => {
    const api = backend(), page = {};
    const first = await acquirePageGPU(api, page);
    const other = await acquirePageGPU(api, page);
    const failed = first.programs(async () => { throw Error('pipeline failure'); });
    assert.equal(other.programs(() => assert.fail()), failed);
    await assert.rejects(failed, /pipeline failure/);
    const next = other.programs(async () => ({ layout: 'ok' }));
    assert.equal(first.programs(() => assert.fail()), next);
    assert.equal((await next).layout, 'ok');
    assert.equal(api.adapters, 1);
    first.release();
    other.release();
});
