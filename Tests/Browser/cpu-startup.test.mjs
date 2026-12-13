import assert from 'node:assert/strict';
import { test } from 'node:test';
import { startCPUFirstGPU } from '../../Sources/Rune/Resources/Web/rune-web-cpu-start.mjs';

function host(replies, args = {}) {
    const controller = new AbortController();
    const timers = [], events = [];
    const result = startCPUFirstGPU({
        step(event, capabilities, time) {
            events.push([event, capabilities, time]);
            assert(replies.length, 'unexpected startup event');
            return replies.shift();
        },
        webgl: () => { events.push('gl'); },
        webgpu: null, asyncPipelines: false, allowWebGL: true, signal: controller.signal,
        schedule(run, ms) { const timer = {run, ms}; timers.push(timer); return timer; },
        cancel(timer) { timer.cancelled = true; },
        clock: () => 1_234,
        ...args
    });
    return { ...result, timers, events, controller };
}

test('an urgent CPU block supersedes a quiet timer and stale event callbacks cannot consume its attempt', async () => {
    const app = host([250, -1, 0, -3]);
    app.frame(false);
    app.frame(false);
    app.frame(true);
    assert.deepEqual(app.timers.map(t => t.ms), [250, 0]);
    assert.equal(app.timers[0].cancelled, true);
    app.timers[0].run();
    assert.equal(app.events.length, 3);
    app.timers[1].run();
    await app.ready;
    app.frame(true);
    assert.deepEqual(app.events, [[0,4,1234], [2,4,1234], [1,4,1234], [3,4,1234], 'gl']);
});

test('a rejected WebGPU probe always falls back in a separate macrotask', async () => {
    const app = host([0, -2, 0, -3], {asyncPipelines: true, webgpu: async () => { throw Error('probe'); }});
    app.frame(false);
    app.timers[0].run();
    await Promise.resolve();
    assert.deepEqual(app.events, [[0,7,1234], [3,7,1234], [5,7,1234]]);
    assert.equal(app.timers[1].ms, 0);
    app.timers[1].run();
    await app.ready;
    assert.equal(app.events.at(-1), 'gl');
});

test('a resolved WebGPU probe never retries and a terminal rejection preserves its cause', async () => {
    const ok = host([0, -2, -1], { webgpu: async () => {}, allowWebGL: false });
    ok.frame(true);
    ok.timers[0].run();
    await ok.ready;
    assert.deepEqual(ok.events.at(-1), [4,1,1234]);
    const failure = Error('WebGPU device unavailable');
    const failed = host([0, -2, -4], { webgpu: async () => { throw failure; }, allowWebGL: false });
    failed.frame(true);
    failed.timers[0].run();
    await assert.rejects(failed.ready, error => error === failure);
    assert.equal(failed.timers.length, 1);
});

test('disposing during a timer or probe settles startup and suppresses the obsolete completion', async () => {
    const waiting = host([250]);
    waiting.frame(false);
    waiting.controller.abort();
    waiting.timers[0].run();
    await waiting.ready;
    assert.equal(waiting.events.length, 1);
    let reject;
    const pending = new Promise((_, fail) => { reject = fail; });
    const probing = host([0, -2], {webgpu: () => pending});
    probing.frame(false);
    probing.timers[0].run();
    probing.controller.abort();
    reject(Error('late failure'));
    await probing.ready;
    await Promise.resolve();
    assert.equal(probing.events.length, 2);
});
