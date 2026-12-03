import assert from 'node:assert/strict';
import test from 'node:test';
import { FIELD_CONTROL_KEYS, MOD_KEYS, webModifierBits, webModifierState } from '../../Sources/Rune/Resources/Web/rune-web-keys.mjs';

// Mirrors the bridge.test.mjs modifier cases of upstream 39ebfbf6f and bcd0aec10.

const keyEvent = (init, locks = []) => ({ ...init, getModifierState: name => locks.includes(name) });

test('lock keys, AltGraph and Hyper map to the syncMods bit layout', () => {
    assert.equal(webModifierBits(keyEvent({ shiftKey: true, metaKey: true })), 1 | 8);
    assert.equal(webModifierBits(keyEvent({}, ['CapsLock', 'NumLock', 'ScrollLock', 'AltGraph', 'Hyper'])), 16 | 32 | 64 | 128 | 256);
    assert.deepEqual(webModifierState(keyEvent({ ctrlKey: true, altKey: true }, ['AltGraph', 'CapsLock'])),
        { capsLock: true, numLock: false, scrollLock: false, altGraph: true, hyper: false });
});

test('events without getModifierState report no lock state', () => {
    assert.equal(webModifierBits({ altKey: true }), 4);
    assert.deepEqual(webModifierState(undefined), { capsLock: false, numLock: false, scrollLock: false, altGraph: false, hyper: false });
});

test('Hyper is a modifier key and the lock/group keys never type into a mirrored field', () => {
    assert.ok(MOD_KEYS.includes('Hyper'));
    for (const key of ['CapsLock', 'NumLock', 'ScrollLock', 'ModeChange', 'GroupNext']) assert.ok(FIELD_CONTROL_KEYS.includes(key), key);
});
