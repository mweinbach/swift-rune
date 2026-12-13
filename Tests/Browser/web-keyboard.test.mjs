import test from 'node:test';
import assert from 'node:assert/strict';
import {keyboardShift, mountWindowKeyboard} from '../../Sources/Rune/Resources/Web/rune-web-keyboard.mjs';

test('keyboard shifts only covered legacy carets within the visible band', () => {
    const caret = [40, 610, 2, 24];
    assert.equal(keyboardShift(caret, [0, 480, 800], false), 170);
    assert.equal(keyboardShift(caret, [0, 480, 800], true), 0);
    assert.equal(keyboardShift(caret, [0, 240, 800, 2], false), 0);
    assert.equal(keyboardShift(caret, [0, 800, 800], false), 0);
    assert.equal(keyboardShift(caret, [580, 620, 800], false), 14);
    assert.equal(keyboardShift([0, 750, 2, 100], [0, 700, 800], false), 100);
    assert.equal(keyboardShift([0, 320, 2, 18], [0, 400, 800], false), 0);
});

test('full-window keyboard docking clears the legacy shift and resets Safari drift outside a drag', () => {
    const win = new EventTarget();
    const canvas = {ownerDocument: {defaultView: win}, style: {translate: '10px 0'}};
    const controller = new AbortController();
    let pressed = true, resets = 0;
    win.scrollY = 20;
    win.scrollTo = (x, y) => {
        assert.deepEqual([x, y], [0, 0]);
        ++resets;
        win.dispatchEvent(new Event('scroll'));
    };
    const positions = [];
    const keyboard = mountWindowKeyboard(canvas, controller.signal, () => pressed, t => positions.push(t));
    const caret = [0, 400, 1, 18];
    keyboard.viewport([0, 360, 640]);
    keyboard.sync({caret});
    assert.deepEqual(positions, []);
    pressed = false;
    keyboard.update();
    assert.equal(canvas.style.translate, '0 -74px');
    keyboard.sync({caret, appHandlesKeyboard: true});
    assert.equal(canvas.style.translate, '10px 0');
    assert.equal(resets, 1);
    win.scrollY = 0.4;
    win.dispatchEvent(new Event('scroll'));
    assert.equal(resets, 1);
    pressed = true;
    win.scrollY = 4;
    win.dispatchEvent(new Event('scroll'));
    assert.equal(resets, 1);
    pressed = false;
    win.dispatchEvent(new Event('scroll'));
    assert.equal(resets, 2);
    keyboard.sync({caret});
    controller.abort();
    assert.equal(canvas.style.translate, '10px 0');
    assert.deepEqual(positions, ['0 -74px', '', '0 -74px', '']);
});
