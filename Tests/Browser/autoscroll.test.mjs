import test from 'node:test';
import assert from 'node:assert/strict';
import { navigatorPlatformHint } from '../../Sources/Rune/Resources/Web/rune-web-autoscroll.mjs';

test('autoscroll platform hints preserve unknown and empty fields', () => {
    assert.equal(navigatorPlatformHint(null), '\x1f\x1f\x1f0');
    assert.equal(navigatorPlatformHint({platform:'Linux',userAgentData:{platform:'unknown',mobile:true}}),
        'unknown\x1fLinux\x1f\x1f1');
});
test('platform strings cannot inject a mobile flag or extra field', () => {
    const nav = {platform:'Win\x1f32', userAgent:'a\x1fb', userAgentData:{platform:'C\x1fS\x1f', mobile:'true'}};
    assert.deepEqual(navigatorPlatformHint(nav).split('\x1f'), ['C S ', 'Win 32', 'a b', '0']);
});
