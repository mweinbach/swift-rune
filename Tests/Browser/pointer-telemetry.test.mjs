import test from 'node:test';
import assert from 'node:assert/strict';
import { mountWebKitGestures, packPointerTelemetry, pointerSamples, rememberWheelSource, wheelMetadata } from '../../Sources/Rune/Resources/Web/rune-web-pointer.mjs';

test('wheel ticks survive native and accessibility forwarding without synthetic values', () => {
    const original = {deltaY:100, wheelDeltaY:-120};
    const throughNative = {wheelDeltaX:0, wheelDeltaY:-100};
    const throughMirror = {wheelDeltaX:0, wheelDeltaY:-100};
    rememberWheelSource(throughNative, original);
    rememberWheelSource(throughMirror, throughNative);
    assert.deepEqual(wheelMetadata(throughMirror), {wheelDeltaX:undefined, wheelDeltaY:-120});
    assert.deepEqual(wheelMetadata({wheelDeltaX:NaN, wheelDeltaY:Infinity}),
        {wheelDeltaX:undefined, wheelDeltaY:undefined});
    assert.deepEqual(wheelMetadata({wheelDeltaX:120, wheelDeltaY:0}), {wheelDeltaX:120, wheelDeltaY:0});
});

test('pointer measurements distinguish missing pressure, zero pressure, mouse and pen', () => {
    assert.deepEqual(packPointerTelemetry({ pointerId: 7, pressure: 0.5, width: 1, height: 1, buttons: 2 }),
        [0, 7, null, 0, 0, 0, null, null, null, 0]);
    assert.deepEqual(packPointerTelemetry({ pointerType: 'touch', pointerId: 9, pressure: 0, width: 12, height: 8, buttons: 2 }),
        [1, 9, 0, 0, 0, 0, 12, 8, null, 0]);
    assert.deepEqual(packPointerTelemetry({ pointerType: 'pen', pointerId: -9, pressure: NaN, width: 0, height: Infinity,
        tangentialPressure: 0, tiltY: Number.NaN, button: 5 }), [2, 0, null, 0, 0, 0, null, null, null, 1]);
    assert.deepEqual(packPointerTelemetry({ pressure: 0.125, tiltX: -54, buttons: 34 }, {
        pointerType: 'pen', pointerId: 99, tiltY: 29, twist: 345, width: 2, height: 3, tangentialPressure: 0.4
    }), [2, 99, 0.125, -54, 29, 345, 2, 3, 0.4, 3]);
});

test('coalesced pointer samples keep order, bound bursts and fall back to the DOM event', () => {
    const stream = Array.from({length: 262}, (_, timeStamp) => ({ timeStamp }));
    const pen = {pointerType: 'pen', button: -1, getCoalescedEvents: () => stream};
    assert.deepEqual(pointerSamples('pointermove', pen), stream.slice(6));
    assert.deepEqual(pointerSamples('pointerup', pen), [pen]);
    const empty = {pointerType: 'pen', getCoalescedEvents: () => []};
    assert.deepEqual(pointerSamples('pointermove', empty), [empty]);
    const touch = {...pen, pointerType: 'touch', button: 0};
    assert.deepEqual(pointerSamples('pointermove', touch), [touch]);
});

function trackpad(t, claimed = true) {
    const win = new EventTarget();
    const doc = Object.assign(new EventTarget(), { defaultView: win });
    const canvas = Object.assign(new EventTarget(), { ownerDocument: doc });
    const controller = new AbortController(), sent = [];
    t.after(() => controller.abort());
    const host = mountWebKitGestures(canvas, controller.signal, target => target === doc,
        event => ({ x: event.clientX - 10, y: event.clientY - 20 }),
        event => { sent.push(event); return claimed; });
    function fire(type, data = {}) {
        const target = type.startsWith('pointer') ? canvas : type === 'blur' ? win : doc;
        const event = Object.assign(new Event(type, { cancelable: true }), data);
        target.dispatchEvent(event);
        return event.defaultPrevented;
    }
    return { fire, controller, sent, host };
}

test('Safari trackpad gestures deliver local incremental deltas and keep the last valid position', t => {
    const { fire, sent, host } = trackpad(t);
    assert.equal(fire('gesturestart', { clientX: 60, clientY: 90, scale: 1, rotation: 0 }), true);
    assert.equal(host.forwarding, true);
    assert.equal(fire('gesturechange', { scale: 1.5, rotation: 10 }), true);
    fire('gesturechange', { scale: -1, rotation: NaN });
    fire('gesturechange', { scale: 3, rotation: 2, clientX: 65, clientY: 91 });
    fire('gestureend', { scale: 1.5, rotation: 2 });
    assert.equal(host.forwarding, false);
    assert.deepEqual(sent[0], { kind: 'gestureStart', x: 50, y: 70 });
    assert.deepEqual(sent.slice(1).map(e => [e.phase, e.scaleDelta, e.rotationDegrees, e.x, e.y]), [
        ['began', 0, 0, 50, 70], ['changed', 0.5, -10, 50, 70],
        ['changed', 1, 8, 55, 71], ['ended', -0.5, 0, 55, 71]
    ]);
});

test('unclaimed gestures stay with the browser and active touch pointers own their own pinch', t => {
    const unclaimed = trackpad(t, false);
    assert.equal(unclaimed.fire('gesturestart'), false);
    assert.equal(unclaimed.fire('gesturechange', { scale: 2 }), false);
    assert.equal(unclaimed.sent.length, 1);
    const { fire, host, sent } = trackpad(t);
    const touch = { pointerType: 'touch', pointerId: 4 };
    fire('pointerdown', touch);
    assert.equal(fire('gesturestart'), true);
    assert.equal(fire('gesturechange', { scale: 3 }), true);
    assert.equal(host.forwarding, false);
    fire('pointerup', touch);
    fire('gestureend');
    assert.equal(sent.length, 1);
    fire('gesturestart');
    fire('pointerdown', touch);
    assert.equal(host.forwarding, false);
    assert.equal(sent.at(-1).cancelled, true);
});

test('blur, restart, inactivity and disposal clean up trackpad ownership', t => {
    t.mock.timers.enable({ apis: ['setTimeout'] });
    const { fire, controller, sent, host } = trackpad(t);
    fire('gesturestart');
    fire('gesturestart');
    assert.equal(sent[2].cancelled, true);
    fire('blur');
    assert.equal(sent.at(-1).cancelled, true);
    assert.equal(host.forwarding, false);
    fire('gesturestart');
    t.mock.timers.tick(1400);
    fire('gesturechange', { scale: 1.2 });
    t.mock.timers.tick(1499);
    assert.equal(host.forwarding, true);
    t.mock.timers.tick(1);
    assert.equal(host.forwarding, false);
    assert.equal(sent.at(-1).cancelled, true);
    fire('gesturestart');
    controller.abort();
    const count = sent.length;
    t.mock.timers.tick(2000);
    assert.equal(sent.length, count);
    assert.equal(host.forwarding, false);
});
