import assert from 'node:assert/strict';
import { test } from 'node:test';
import { runeAppBadge } from '../../Sources/Rune/Resources/Web/rune-web-badge.mjs';

test('application badges bind navigator and preserve the full unsigned count', () => {
    const calls = [];
    const target = {
        setAppBadge(count) { assert.equal(this, target); calls.push(count); },
        clearAppBadge(...args) { assert.equal(this, target); calls.push(args); }
    };
    assert.equal(runeAppBadge(4, target), 1);
    assert.equal(runeAppBadge(-1, target), 1);
    assert.equal(runeAppBadge(0, target), 1);
    assert.deepEqual(calls, [4, 4294967295, []]);
});

test('each badge operation checks only its own method and handles missing or denied APIs', async () => {
    assert.equal(runeAppBadge(42, null), 0);
    assert.equal(runeAppBadge(42, { clearAppBadge() {} }), 0);
    assert.equal(runeAppBadge(0, { setAppBadge() {} }), 0);
    assert.equal(runeAppBadge(42, { setAppBadge() { throw new Error('permission'); } }), 0);
    assert.equal(runeAppBadge(0, { get clearAppBadge() { throw new Error('denied'); } }), 0);
    assert.equal(runeAppBadge(0, { clearAppBadge() { return Promise.reject(new Error('denied')); } }), 1);
    await new Promise(resolve => setTimeout(resolve, 0));
});
