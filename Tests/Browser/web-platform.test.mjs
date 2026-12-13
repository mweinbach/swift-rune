import test from "node:test";
import assert from "node:assert/strict";

test('mobile keyboard history uses the browser-selected primary modifier', async () => {
    const {isMac} = await import('../../Sources/Rune/Resources/Web/rune-web.mjs');
    for (const platform of ['macOS', ' iPhone', 'iOS', 'iPadOS', 'ipod', 'MacIntel']) {
        assert.ok(isMac({userAgentData:{platform:' UNKNOWN '}, platform}));
        assert.ok(isMac({userAgentData:{platform}, platform:'Linux'}));
    }
    assert.equal(isMac({platform:'iPhone', userAgentData:{platform:'Windows'}}), false);
    assert.equal(isMac({platform:'Linux armv8l'}), false);
    assert.equal(isMac(null), false);
});
