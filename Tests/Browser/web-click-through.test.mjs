import test from 'node:test';
import assert from 'node:assert/strict';
import {clickThroughPointHits, mountClickThrough} from '../../Sources/Rune/Resources/Web/rune-web-click-through.mjs';

class Input extends Event {
    constructor(type, source = {}) {
        super(type, {cancelable: true});
        for (const key of ['clientX','clientY','pointerId','pointerType','button','deltaY','changedTouches']) {
            this[key] = source[key];
        }
    }
}

function fixture() {
    const win = Object.assign(new EventTarget(), {PointerEvent: Input, WheelEvent: Input});
    const doc = Object.assign(new EventTarget(), {defaultView: win});
    const canvas = Object.assign(new EventTarget(), {ownerDocument: doc, style: {pointerEvents: 'initial'}});
    const controller = new AbortController();
    const events = [];
    for (const name of ['pointermove', 'pointerdown', 'pointerup', 'pointercancel', 'wheel']) {
        canvas.addEventListener(name, event => { events.push(event.type); event.preventDefault(); });
    }
    const sync = mountClickThrough(canvas, null, controller.signal,
        e => ({x: e.clientX - 10, y: e.clientY - 5}), () => events.push('leave'));
    sync({capture: false, rects: [0, 0, 10, 8]});
    const fire = (kind, x, y, props = {}) => {
        const event = new Input(kind, {clientX: x, clientY: y, pointerId: 9, ...props});
        win.dispatchEvent(event);
        return event.defaultPrevented;
    };
    return {sync, fire, events, canvas, controller};
}

test('rectangle tests use half-open boundaries and reject invalid points', () => {
    const r = [1, 2, 3, 4];
    assert.ok(clickThroughPointHits(r, 1, 2));
    assert.ok(!clickThroughPointHits(r, 3, 3));
    assert.ok(!clickThroughPointHits(r, 2, 4));
    assert.ok(!clickThroughPointHits(r, NaN, 2));
});

test('clicks and wheels over empty space stay on the page, including after a drag', async () => {
    const {fire, events, canvas, controller} = fixture();
    assert.equal(canvas.style.pointerEvents, 'none');
    assert.equal(fire('pointerdown', 30, 20), false);
    assert.equal(fire('wheel', 30, 20), false);
    assert.equal(fire('pointerdown', 10, 5), true);
    assert.equal(canvas.style.pointerEvents, 'auto');
    assert.equal(fire('pointermove', 100, 100), true);
    assert.equal(fire('pointerup', 100, 100), true);
    assert.equal(fire('click', 100, 100), true);
    assert.equal(canvas.style.pointerEvents, 'none');
    await Promise.resolve();
    assert.deepEqual(events, ['pointerdown', 'pointermove', 'pointerup', 'leave']);
    assert.equal(fire('wheel', 12, 8, {deltaY: 6}), true);
    assert.equal(events.at(-1), 'wheel');
    controller.abort();
    assert.equal(canvas.style.pointerEvents, 'initial');
    assert.equal(fire('wheel', 12, 8), false);
});

test('stationary hit changes and capture re-evaluate the latest pointer', () => {
    const {fire, canvas, sync, controller} = fixture();
    fire('pointermove', 10, 5);
    assert.equal(canvas.style.pointerEvents, 'auto');
    sync({capture: false, rects: []});
    assert.equal(canvas.style.pointerEvents, 'none');
    sync({capture: true, rects: []});
    assert.equal(canvas.style.pointerEvents, 'auto');
    fire('blur');
    assert.equal(canvas.style.pointerEvents, 'none');
    controller.abort();
});

test('only touches beginning on a Rune target prevent host panning', () => {
    const {fire, controller} = fixture();
    const touches = x => ({changedTouches: [{identifier: 3, clientX: x, clientY: 6}]});
    assert.equal(fire('touchstart', 35, 6, touches(35)), false);
    assert.equal(fire('touchmove', 11, 6, touches(11)), false);
    assert.equal(fire('touchstart', 11, 6, touches(11)), true);
    assert.equal(fire('touchmove', 35, 6, touches(35)), true);
    fire('touchend', 35, 6, touches(35));
    assert.equal(fire('touchmove', 35, 6, touches(35)), false);
    controller.abort();
});
