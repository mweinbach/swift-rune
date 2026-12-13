import assert from 'node:assert/strict';
import { test } from 'node:test';
import { createRunePageClock } from '../../Sources/Rune/Resources/Web/rune-page-clock.mjs';

test('one pointer sample recovers raw page milliseconds across a synthetic clock restart', () => {
    let samples = 0, source = 3500;
    const read = createRunePageClock({performance: {now() { samples++; return source; }}});
    const before = read();
    assert.equal(read.rawMilliseconds(before), 3500);
    assert.equal(samples, 1);
    source = 0;
    assert.equal(read(), before);
    assert.equal(read.rawMilliseconds(before), null);
    source = 12.25;
    const after = read();
    assert.equal(after, 3512.25);
    assert.equal(read.rawMilliseconds(after), 12.25);
    assert.equal(read.rawMilliseconds(3400), null);
    assert.equal(read.rawMilliseconds(Infinity), null);
    assert.equal(read.rawMilliseconds(NaN), null);
    assert.equal(samples, 3);
});

test('a missing source does not advance or corrupt the monotonic clock', () => {
    const page = {performance: {now: () => 875}};
    const read = createRunePageClock(page);
    assert.equal(read(), 875);
    delete page.performance;
    assert.equal(read(), 875);
    page.performance = {now: () => 7};
    assert.equal(read.rawMilliseconds(read()), 7);
});
