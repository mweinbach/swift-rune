import assert from 'node:assert/strict';
import test from 'node:test';
import {countDrift, finishGPUFrame, finishLimitMs, HandoverTimeout} from '../../Sources/Rune/Resources/Web/rune-web-handover.mjs';

test('handover compares RGB across BGRA alignment and inverted WebGL rows', () => {
    const cpu = new Uint8Array([10,5,9,100, 11,6,9,255, 0,255,1,3, 4,5,6,10]);
    const gpu = new Uint8Array([9,5,10,255, 9,6,12,255, 0,0,0,0, 7,221,1,255, 6,5,4,255, 0,0,0,0]);
    const flipped = new Uint8Array([1,221,7,255, 4,5,6,255, 10,5,9,255, 12,6,9,255]);
    const expected = [2,4,34, 0,1,1,2, 0,1,0,255,1,1,221,7];
    assert.deepEqual(countDrift(cpu, gpu, 2, 2, 12, true, false), expected);
    assert.deepEqual(countDrift(cpu, flipped, 2, 2, 8, false, true), expected);
    assert.deepEqual(countDrift(cpu, cpu, 2, 2, 8, false, false),
        [0,4,0, 0xffffffff,0xffffffff,0,0, 0,0,0,0,0,0,0,0]);
});

test('an unresponsive GPU times out while disposal cancels the barrier', async () => {
    assert.equal(finishLimitMs, 5000);
    const renderer = {device:{queue:{onSubmittedWorkDone() { return new Promise(() => {}); }}}};
    const controller = new AbortController();
    await assert.rejects(finishGPUFrame(renderer, controller.signal, 2), HandoverTimeout);
    const second = finishGPUFrame(renderer, controller.signal);
    controller.abort();
    await second;
});

test('timed-out WebGL gets a last poll and exactly one fence release', async () => {
    let polls = 0, released = 0, cancelled = 0;
    const gl = {
        WAIT_FAILED: 1, TIMEOUT_EXPIRED: 2,
        fenceSync: () => ({}), isContextLost: () => false, flush() {},
        clientWaitSync() { return ++polls === 2 ? 3 : this.TIMEOUT_EXPIRED; },
        deleteSync() { ++released; }
    };
    globalThis.requestAnimationFrame = () => 99;
    globalThis.cancelAnimationFrame = id => { assert.equal(id, 99); ++cancelled; };
    try {
        const controller = new AbortController();
        await finishGPUFrame({gl}, controller.signal, 2);
        controller.abort();
        assert.equal(polls,2);
        assert.equal(released,1);
        assert.equal(cancelled,1);
        gl.clientWaitSync = () => gl.WAIT_FAILED;
        await assert.rejects(finishGPUFrame({gl}, new AbortController().signal), /fence failed/);
        assert.equal(released,2);
    } finally {
        delete globalThis.requestAnimationFrame;
        delete globalThis.cancelAnimationFrame;
    }
});
