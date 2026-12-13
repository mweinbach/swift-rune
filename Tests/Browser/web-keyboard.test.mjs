import test from 'node:test';
import assert from 'node:assert/strict';
import { selectRuneCanvas } from '../../Sources/Rune/Resources/Web/rune-web-page.mjs';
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

function viewportFixture(t) {
    const undo = [];
    function global(name, value) {
        const previous = Object.getOwnPropertyDescriptor(globalThis, name);
        Object.defineProperty(globalThis, name, {value, configurable:true});
        undo.push(() => previous ? Object.defineProperty(globalThis,name,previous) : delete globalThis[name]);
    }
    const queue = new Map();
    let index = -1, reads = 0;
    const win = Object.assign(new EventTarget(), {
        innerHeight: 800, innerWidth: 380,
        visualViewport: Object.assign(new EventTarget(), {height: 800, width: 380, scale: 1, offsetTop: 0}),
        requestAnimationFrame(callback) {queue.set(++index, callback); return index;},
        cancelAnimationFrame(token) {queue.delete(token);},
        getComputedStyle() {
            ++reads;
            return {height: '800px', paddingTop: '10px', paddingBottom: '20px', paddingLeft: '0px',
                paddingRight: '0px', fontSize: '16px'};
        }
    });
    function node() {
        return Object.assign(new EventTarget(), {
            remove(){}, append(){}, hasAttribute(){return false;}, setAttribute(){}, removeAttribute(){},
            style: {getPropertyValue(k){return this[k] ?? ''}, setProperty(k,v){this[k]=v}, getPropertyPriority(){return '';}}
        });
    }
    const doc = Object.assign(new EventTarget(), {
        defaultView:win, createElement:node, body:node(), documentElement:node(), title:'Fixture',
    });
    const canvas = Object.assign(node(), {ownerDocument:doc});
    const controller = new AbortController(), snapshots = [];
    global("ResizeObserver", class {observe(){} disconnect(){}});
    win.ResizeObserver = globalThis.ResizeObserver;
    t.after(() => { controller.abort(); for(const reset of undo.reverse()) reset(); });
    const selected = selectRuneCanvas(canvas, {fullViewport:true});
    selected.viewport.watch(()=>{}, {signal:controller.signal}, v => snapshots.push(v));
    function tick(){
        const jobs = Array.from(queue.values()); queue.clear();
        for(const job of jobs) job(16);
    }
    tick();
    snapshots.length = 0; reads = 0;
    return {win, selected, snapshots, tick, queue, get reads(){ return reads; }, vv:win.visualViewport};
}

test("coalesce keyboard visualViewport bursts and cancel pending callbacks on dispose (#6666)", t => {
    const f = viewportFixture(t);
    for (const [event, height] of [["resize",700], ["scroll",540], ["resize",420]]) {
        f.vv.height = height;
        f.vv.dispatchEvent(new Event(event));
    }
    assert.equal(f.snapshots.length, 0, "visual viewport burst should wait for animation frame");
    assert.equal(f.queue.size, 1);
    f.tick();
    assert.deepEqual(f.snapshots, [[0,420,800]]);
    assert.equal(f.reads, 0, "a visual-only burst should reuse safe-area measurements");
    f.vv.height = 800;
    f.vv.dispatchEvent(new Event("resize"));
    f.selected.dispose();
    assert.equal(f.queue.size, 0);
    f.tick();
    assert.equal(f.snapshots.length, 1);
});

test('rotation refreshes safe areas and a layout resize consumes an outstanding visual frame', t => {
    const f = viewportFixture(t);
    f.win.screen = { orientation: { type: 'landscape-primary' } };
    f.vv.dispatchEvent(new Event('resize'));
    f.tick();
    assert.equal(f.reads, 1);
    f.vv.height = 530;
    f.vv.dispatchEvent(new Event('scroll'));
    f.win.dispatchEvent(new Event('resize'));
    assert.equal(f.queue.size, 0);
    assert.equal(f.reads, 2);
    assert.deepEqual(f.snapshots, [[0, 530, 800]]);
    f.selected.dispose();
});
