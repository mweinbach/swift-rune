import assert from 'node:assert/strict';
import test from 'node:test';
import { createRuneWakeLock } from '../../Sources/Rune/Resources/Web/rune-web-wake-lock.mjs';

// Mirrors upstream bridge.test.mjs syncKeepAwake cases (38695c064).

class FakeDoc {
    constructor() { this.visibilityState = 'visible'; this.listeners = new Map(); }
    addEventListener(name, fn) { this.listeners.set(name, fn); }
    removeEventListener(name, fn) { if (this.listeners.get(name) === fn) this.listeners.delete(name); }
    setVisible(visible) { this.visibilityState = visible ? 'visible' : 'hidden'; this.listeners.get('visibilitychange')?.(); }
}

function fakeNav({ deny = false } = {}) {
    const sentinels = [];
    const nav = {
        requests: 0,
        wakeLock: {
            request(type) {
                assert.equal(type, 'screen');
                nav.requests++;
                if (deny) return Promise.reject(new Error('NotAllowedError'));
                const listeners = [];
                const sentinel = {
                    released: false,
                    addEventListener: (name, fn) => { if (name === 'release') listeners.push(fn); },
                    release() { this.released = true; listeners.forEach(fn => fn()); return Promise.resolve(); },
                };
                sentinels.push(sentinel);
                return Promise.resolve(sentinel);
            },
        },
    };
    return { nav, sentinels };
}

const tick = () => new Promise(resolve => setTimeout(resolve, 0));

test('keep awake acquires one screen lock and releases it when no longer wanted', async () => {
    const doc = new FakeDoc();
    const { nav, sentinels } = fakeNav();
    const lock = createRuneWakeLock({ doc, nav });
    lock.sync(true);
    lock.sync(true);
    await tick();
    assert.equal(nav.requests, 1);
    assert.equal(lock.held, true);
    lock.sync(false);
    assert.equal(sentinels[0].released, true);
    assert.equal(lock.held, false);
});

test('a hidden page defers the request and re-acquires on becoming visible after the browser released it', async () => {
    const doc = new FakeDoc();
    const { nav, sentinels } = fakeNav();
    const lock = createRuneWakeLock({ doc, nav });
    doc.visibilityState = 'hidden';
    lock.sync(true);
    await tick();
    assert.equal(nav.requests, 0);
    doc.setVisible(true);
    await tick();
    assert.equal(nav.requests, 1);
    // The browser drops the lock when the tab hides.
    sentinels[0].release();
    doc.setVisible(false);
    doc.setVisible(true);
    await tick();
    assert.equal(nav.requests, 2);
    assert.equal(lock.held, true);
});

test('releasing while a request is in flight discards the late sentinel', async () => {
    const doc = new FakeDoc();
    const { nav, sentinels } = fakeNav();
    const lock = createRuneWakeLock({ doc, nav });
    lock.sync(true);
    lock.sync(false);
    await tick();
    assert.equal(sentinels[0].released, true);
    assert.equal(lock.held, false);
});

test('unsupported or denied wake locks fail soft; dispose releases and stops listening', async () => {
    const doc = new FakeDoc();
    createRuneWakeLock({ doc, nav: {} }).sync(true);
    const denied = fakeNav({ deny: true });
    const lock = createRuneWakeLock({ doc, nav: denied.nav });
    lock.sync(true);
    await tick();
    assert.equal(lock.held, false);
    lock.sync(true);
    await tick();
    assert.equal(denied.nav.requests, 2, 'a denied request can be retried');
    const ok = fakeNav();
    const doc2 = new FakeDoc();
    const live = createRuneWakeLock({ doc: doc2, nav: ok.nav });
    live.sync(true);
    await tick();
    live.dispose();
    assert.equal(ok.sentinels[0].released, true);
    assert.equal(doc2.listeners.has('visibilitychange'), false);
    live.sync(true);
    await tick();
    assert.equal(ok.nav.requests, 1, 'a disposed lock never requests again');
});
