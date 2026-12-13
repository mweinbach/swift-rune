import test from 'node:test';
import assert from 'node:assert/strict';
import { packPointerTelemetry, pointerSamples, rememberWheelSource, wheelMetadata } from '../../Sources/Rune/Resources/Web/rune-web-pointer.mjs';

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
    const stream = Array.from({length: 70}, (_, timeStamp) => ({ timeStamp }));
    const pen = {pointerType: 'pen', button: -1, getCoalescedEvents: () => stream};
    assert.deepEqual(pointerSamples('pointermove', pen), stream.slice(6));
    assert.deepEqual(pointerSamples('pointerup', pen), [pen]);
    const empty = {pointerType: 'pen', getCoalescedEvents: () => []};
    assert.deepEqual(pointerSamples('pointermove', empty), [empty]);
    const touch = {...pen, pointerType: 'touch', button: 0};
    assert.deepEqual(pointerSamples('pointermove', touch), [touch]);
});
