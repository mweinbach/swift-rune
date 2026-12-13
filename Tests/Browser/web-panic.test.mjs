import assert from 'node:assert/strict';
import test from 'node:test';
import {dispatchPanic, guardRuneExports, recordPanic, registerRunePanicCleanup} from '../../Sources/Rune/Resources/Web/rune-web-panic.mjs';

function target() {
    const el = new EventTarget();
    el.attrs = new Map();
    el.setAttribute = (k,v) => el.attrs.set(k,v);
    el.ownerDocument = {defaultView:{CustomEvent}};
    return el;
}

test('runepanic bubbles with structured detail and allows host suppression', () => {
    const canvas = target();
    canvas.addEventListener('runepanic', event => {
        assert.ok(event.bubbles && event.cancelable);
        assert.deepEqual(event.detail, {message:'failed', phase:'handler', location:null});
        event.preventDefault();
    });
    assert.equal(dispatchPanic(canvas, 'failed', null, 'handler'), true);
    assert.equal(canvas.attrs.get('data-rune-panicked'), 'true');
});

test('one terminal trap marks siblings and cannot reenter an invalid reactor', t => {
    const primary = target(), child = target();
    const memory = new WebAssembly.Memory({initial:1});
    const reports = [], logs = [];
    t.mock.method(console, 'error', (...args) => logs.push(args));
    let calls = 0;
    const exports = {
        memory,
        rune_web_event() {
            calls++;
            recordPanic(memory, 'failed', 'Demo.swift:17', 'view');
            throw new WebAssembly.RuntimeError('unreachable');
        },
        rune_web_dispose() { calls++; }
    };
    const a = guardRuneExports(exports, () => primary), b = guardRuneExports(exports, () => child);
    primary.addEventListener('runepanic', event => {
        reports.push(event.detail);
        assert.throws(() => a.rune_web_event(), WebAssembly.RuntimeError);
    });
    assert.throws(() => b.rune_web_event(), WebAssembly.RuntimeError);
    assert.throws(() => a.rune_web_event(), WebAssembly.RuntimeError);
    assert.deepEqual(reports, [{message:'failed', phase:'view', location:'Demo.swift:17'}]);
    assert.equal(logs.length, 1);
    assert.equal(child.attrs.get('data-rune-panicked'), 'true');
    b.rune_web_dispose();
    a.rune_web_dispose();
    assert.equal(calls, 1);
});

test('fatal teardown stops every live listener before reporting and never calls the trapped guest', t => {
    const memory = new WebAssembly.Memory({initial:1});
    const canvas = target(), calls = [];
    const trap = new WebAssembly.RuntimeError('unreachable');
    const wasm = guardRuneExports({
        memory,
        fail() { calls.push('guest'); throw trap; },
        rune_web_dispose() { calls.push('guest dispose'); }
    }, () => canvas);
    t.mock.method(console, 'error', message => calls.push(message.startsWith('rune panicked') ? 'report' : 'failure'));
    canvas.addEventListener('runepanic', () => calls.push('event'));
    const retire = registerRunePanicCleanup(memory, () => calls.push('retired'));
    retire();
    registerRunePanicCleanup(memory, () => { calls.push('first'); throw Error('bad cleanup'); });
    registerRunePanicCleanup(memory, () => {
        calls.push('second');
        wasm.fail();
        wasm.rune_web_dispose();
    });
    assert.throws(wasm.fail, error => error === trap);
    assert.throws(wasm.fail, error => error === trap);
    assert.deepEqual(calls, ['guest', 'event', 'first', 'failure', 'second', 'report']);
});

test('a host exception keeps the reactor alive and unrelated memories are independent', t => {
    t.mock.method(console, 'error', () => {});
    const canvas = target(), actual = [];
    canvas.addEventListener('runepanic', e => actual.push(e.detail));
    const exports = {
        memory:new WebAssembly.Memory({initial:1}),
        rune_web_frame() { throw new WebAssembly.RuntimeError('bounds'); },
        host() { throw new TypeError('network'); },
        ready() { return 1; }
    };
    const a = guardRuneExports(exports, () => canvas);
    const b = guardRuneExports({...exports, memory:new WebAssembly.Memory({initial:1})}, () => canvas);
    assert.throws(() => a.host(), TypeError);
    assert.equal(a.ready(), 1);
    assert.equal(actual.length, 0);
    assert.throws(() => a.rune_web_frame(), WebAssembly.RuntimeError);
    assert.deepEqual(actual, [{message:'bounds', phase:'view', location:null}]);
    assert.equal(b.ready(), 1);
});
