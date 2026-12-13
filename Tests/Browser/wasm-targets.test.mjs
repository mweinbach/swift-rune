import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import { readFileSync } from 'node:fs';
import test from 'node:test';
import { fileURLToPath } from 'node:url';

const root = fileURLToPath(new URL('../../', import.meta.url));

test('the web build opts both Swift and C into the browser host', () => {
    const script = readFileSync(new URL('../../scripts/build-web.sh', import.meta.url), 'utf8');
    assert.match(script, /-Xcc\s+-DRUNE_BROWSER_TEXT\b/);
    assert.match(script, /-Xswiftc\s+-DRUNE_BROWSER_TEXT\b/);
    const manifest = readFileSync(new URL('../../Package.swift', import.meta.url), 'utf8');
    assert.doesNotMatch(manifest, /\.define\(\s*"RUNE_BROWSER_TEXT"/);
});

// Check the actual preprocessed C declarations. Swift's two wasm hosts share
// the same target triple, so __wasi__ alone cannot imply a browser import.
function imports(browser) {
    const args = ['-E', '-P', '-D__wasi__', '-I', 'Sources/CRuneDesktopText/include'];
    if (browser) args.push('-DRUNE_BROWSER_TEXT');
    args.push('Sources/CRuneDesktopText/BrowserText.c', 'Sources/CRuneDesktopText/BrowserWake.c');
    const output = execFileSync('clang', args, { cwd: root, encoding: 'utf8', maxBuffer: 8 * 1024 * 1024 });
    return [...output.matchAll(/import_module\("rune_text"\)\s*,\s*import_name\("([^"]+)"\)/g)]
        .map(match => match[1]);
}

test('standalone WASI emits no JS wake, clock, spell or text imports', () => {
    assert.deepEqual(imports(false), []);
    const web = imports(true);
    for (const required of ['wake', 'timezoneOffset', 'spell_request', 'spell_read', 'create', 'caret', 'dictionary_lines']) {
        assert.ok(web.includes(required), required);
    }
});
