import assert from 'node:assert/strict';
import test from 'node:test';
import { accessibilitySchedule } from '../../Sources/Rune/Resources/Web/rune-web-accessibility.mjs';

function harness(supportsIdle = true) {
    const timers = [], idles = [];
    const clock = {
        setTimeout(run, delay) { return timers.push({run, delay}) - 1; },
        clearTimeout(id) { timers[id].cancelled = true; },
        requestIdleCallback(run, {timeout}) { return idles.push({run, timeout}) - 1; },
        cancelIdleCallback(id) { idles[id].cancelled = true; }
    };
    if (!supportsIdle) delete clock.requestIdleCallback;
    const state = {timers, idles, count: 0};
    return Object.assign(state, accessibilitySchedule(() => ++state.count, clock));
}

test('one idle pull is delivered even when Blink wakes after the backstop', () => {
    for (const idleFirst of [false, true]) {
        const s = harness();
        s.update(-2);
        s.update(-2);
        s.update(-4);
        assert.deepEqual(s.idles.map(it => it.timeout), [250]);
        assert.deepEqual(s.timers.map(it => it.delay), [300]);
        const pair = [s.idles[0], s.timers[0]];
        if (!idleFirst) pair.reverse();
        pair[0].run();
        assert.equal(s.count, 1);
        assert.equal(pair[1].cancelled, true);
        pair[1].run();
        assert.equal(s.count, 1);
    }
});

test('a busy browser without requestIdleCallback still waits for the idle budget', () => {
    const s = harness(false);
    s.update(-2);
    assert.equal(s.timers[0].delay, 250);
    assert.equal(s.idles.length, 0);
    s.timers[0].run();
    assert.equal(s.count, 1);
});

test('settle and idle handoffs reject stale attempts including zero timer IDs', () => {
    const s = harness();
    s.update(-2);
    s.update(-1);
    assert.equal(s.timers[0].cancelled, true);
    assert.equal(s.idles[0].cancelled, true);
    s.update(-34);
    s.update(-4);
    assert.deepEqual(s.timers.map(it => it.delay), [300, 150, 30]);
    assert.equal(s.timers[1].cancelled, true);
    s.idles[0].run();
    s.timers[1].run();
    assert.equal(s.count, 0);
    s.timers[2].run();
    assert.equal(s.count, 1);
    s.update(-1);
    s.update(-2);
    assert.equal(s.timers[3].cancelled, true);
    s.idles[1].run();
    assert.equal(s.count, 2);
});

test('demand, cancellation, and disposal invalidate both pending callbacks', () => {
    for (const command of [-3, 0, 200, null]) {
        const s = harness();
        s.update(-2);
        if (command === null) s.cancel();
        else s.update(command);
        s.idles[0].run();
        s.timers[0].run();
        assert.equal(s.count, 0);
    }
});
