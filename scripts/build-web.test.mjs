import { strict as assert } from 'node:assert';
import { spawn, spawnSync } from 'node:child_process';
import { once } from 'node:events';
import { setTimeout as delay } from 'node:timers/promises';
import { chmodSync, copyFileSync, existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import test from 'node:test';

// Exercise the real staging, stripping and analysis paths without downloading a Swift SDK.
function fixture(t) {
    const dir = mkdtempSync(join(tmpdir(), 'rune web '));
    t.after(() => rmSync(dir, {recursive: true, force: true}));
    const scripts = join(dir, 'scripts');
    mkdirSync(scripts);
    for (const file of ['build-web.sh', 'watch-web.py', 'web-loader.mjs', 'wasm-size-report.mjs', 'wasm-size-report.py']) {
        copyFileSync(new URL(file, import.meta.url), join(scripts, file));
    }
    for (const kind of ['Fonts', 'GL', 'Web']) {
        const target = join(dir, 'Sources', 'Rune', 'Resources', kind);
        mkdirSync(target, {recursive: true});
        writeFileSync(join(target, 'marker'), kind);
        if (kind === 'Web') writeFileSync(join(target, 'rune-spellbook.wasm'), 'spell');
    }
    const input = Buffer.from([0, 97, 115, 109, 1, 0, 0, 0, 0, 5, 4, 110, 97, 109, 101]);
    writeFileSync(join(dir, 'sample.wasm'), input);
    function program(name, script) {
        const path = join(dir, name);
        writeFileSync(path, '#!/usr/bin/env bash\nset -eu\n' + script);
        chmodSync(path, 0o755);
    }
    program('xcrun', 'exec "$@"');
    program('swift', [
        'if [[ $1 == package && $4 == dump-package ]]; then cat "$3/Package.swift"; exit; fi',
        'if [[ " $* " == *" --show-bin-path "* ]]; then pwd; exit; fi',
        'printf "%s\\n" "$@" > flags',
        'echo "Swift build output"',
    ].join('\n'));
    program('wasm-opt', [
        'printf "%s\\n" "$@" > optimizer',
        'cp "$1" "$6"',
    ].join('\n'));
    const build = [join(scripts, 'build-web.sh'), 'wasi', 'sample'];
    const options = {encoding: 'utf8', cwd: dir, env: {...process.env, PATH: dir + ':' + process.env.PATH}};
    const run = (...args) => spawnSync('bash', [...build, ...args], options);
    const watch = (...args) => spawn('bash', [...build, '--watch', ...args], options);
    const text = file => readFileSync(join(dir, file), 'utf8');
    return {dir, input, run, watch, text};
}

test('original invocation builds only the reactor and preserves passthrough compiler arguments', t => {
    const {dir, run, text} = fixture(t);
    const result = run();
    assert.equal(result.status, 0, result.stderr);
    assert.match(text('flags'), /--swift-sdk\nwasi\n--product\nsample\n/);
    assert.match(text('flags'), /--export=rune_web_page_effects\n/);
    assert.doesNotMatch(text('flags'), /--strip/);
    assert.ok(!existsSync(join(dir, 'web')));
    const release = run('--configuration=release', '-Xswiftc', '--size', '--package-path', 'project folder');
    assert.equal(release.status, 0, release.stderr);
    assert.match(text('flags'), /--strip-all\n/);
    assert.match(text('flags'), /-Xswiftc\n--size\n--package-path\nproject folder\n/);
    assert.doesNotMatch(text('flags'), /-Osize/);
    assert.equal(run('--out').status, 2);
    assert.equal(run('-c').status, 2);
});

test('dual GPU stage shares the stripped reactor, copies resources and emits clean JSON', t => {
    const {dir, run, text, input} = fixture(t);
    const result = run('--out', 'web app', '-c', 'debug', '--size', '--dual-gpu', '--report-json');
    assert.equal(result.status, 0, result.stderr);
    assert.equal(JSON.parse(result.stdout).sizes.raw, 8);
    assert.match(result.stderr, /Swift build output/);
    assert.match(text('flags'), /--strip-debug\n/);
    assert.match(text('flags'), /-Osize\n/);
    assert.match(text('flags'), /-c\nrelease\n/);
    assert.doesNotMatch(text('flags'), /\ndebug\n/);
    assert.match(text('optimizer'), /-Oz\n-g\n--all-features\n-o\n/);
    for (const stem of ['app', 'app-webgl']) {
        assert.deepEqual(readFileSync(join(dir, 'web app', stem + '_bg.wasm')), input.subarray(0, 8));
        assert.match(text('web app/' + stem + '.js'), stem === 'app' ? /'webgpu'/ : /'webgl2'/);
    }
    assert.match(text('web app/web-loader.mjs'), /export async function bootRune/);
    for (const kind of ['Fonts', 'GL', 'Web']) assert.equal(text('web app/' + kind + '/marker'), kind);
    assert.equal(text('web app/spell.wasm'), 'spell');
    assert.ok(!existsSync(join(dir, 'web app/math')));
    assert.deepEqual(readFileSync(join(dir, 'sample.wasm')), input);
});

test('names and development builds preserve symbols without changing SwiftPM outputs', t => {
    const {dir, run, text, input} = fixture(t);
    const result = run('-c', 'release', '--size-report', '--names');
    assert.equal(result.status, 0, result.stderr);
    assert.match(result.stdout, /bytes raw \| .* bytes gzip/);
    assert.deepEqual(readFileSync(join(dir, 'web/sample/sample.wasm')), input);
    const dev = run('--dev', '--size', '--opt', '--out', 'preview', '-c', 'release');
    assert.equal(dev.status, 0, dev.stderr);
    assert.match(text('flags'), /-c\ndebug\n/);
    assert.doesNotMatch(text('flags'), /-Osize|--strip|\nrelease\n/);
    assert.ok(!existsSync(join(dir, 'optimizer')));
    assert.deepEqual(readFileSync(join(dir, 'preview/sample.wasm')), input);
});

test('math ships both pinned assets and rejects either changed digest before publishing', t => {
    const {dir, input, run} = fixture(t);
    const math = join(dir, 'Sources', 'RuneKit', 'Resources', 'Math');
    mkdirSync(math, {recursive: true});
    const names = ['ratex-math.wasm.deflate', 'katex-fonts.pack.deflate'];
    const original = names.map(name => readFileSync(
        new URL('../Sources/RuneKit/Resources/Math/' + name, import.meta.url)
    ));
    const symbol = Buffer.from('rune_web_math_enable');
    // A valid custom section bearing the same marker as an exported math entry.
    const wasm = Buffer.concat([input.subarray(0, 8), Buffer.from([0, symbol.length + 1, symbol.length]), symbol]);
    writeFileSync(join(dir, 'sample.wasm'), wasm);
    names.forEach((name, i) => writeFileSync(join(math, name), original[i]));
    const good = run('--out', 'math app');
    assert.equal(good.status, 0, good.stderr);
    for (const [i, name] of names.entries()) {
        const changed = Buffer.from(original[i]);
        changed[0] ^= 1;
        writeFileSync(join(math, name), changed);
        const bad = run('--out', 'math app');
        assert.notEqual(bad.status, 0);
        assert.match(bad.stderr, /SHA-256 mismatch/);
        assert.ok(bad.stderr.includes(name));
        assert.deepEqual(readFileSync(join(dir, 'math app/math', name)), original[i]);
        writeFileSync(join(math, name), original[i]);
    }
});

test('the accessible launch page follows the bundle and respects an authored page', t => {
    const {dir, run, text} = fixture(t);
    const stage = (...args) => {
        const result = run('--out', 'dist', ...args);
        assert.equal(result.status, 0, result.stderr);
    };
    stage('--no-html');
    const path = join(dir, 'dist/index.html');
    assert.ok(!existsSync(path));
    stage();
    const page = text('dist/index.html');
    assert.match(page, /<html lang="en">/);
    assert.match(page, /width=device-width,initial-scale=1,viewport-fit=cover/);
    assert.match(page, /touch-action:pinch-zoom/);
    assert.doesNotMatch(page, /maximum-scale|user-scalable|touch-action:none/);
    assert.match(page, /:focus-visible/);
    assert.match(page, /<main id="status" aria-live="polite">/);
    assert.match(page, /data-product="sample" data-dual="false" data-stamp=""/);
    stage('--dual-gpu');
    const dual = text('dist/index.html');
    assert.match(dual, /data-dual="true"/);
    stage('--no-html');
    assert.equal(text('dist/index.html'), dual);
    const custom = dual.replace(/<!-- generated.*-->/, '<!-- mine -->');
    writeFileSync(path, custom);
    stage();
    assert.equal(text('dist/index.html'), custom);
});

async function watchBuilds({dir, watch, text}, out, args, check) {
    const page = join(dir, out, 'index.html');
    const stamp = () => text(out + '/.stamp').trim();
    const child = watch('--out', out, ...args);
    let stderr = '';
    child.stderr.on('data', chunk => { stderr += chunk; });
    const until = async check => {
        const end = Date.now() + 15000;
        while (Date.now() < end && child.exitCode === null) {
            if (check()) return;
            await delay(50);
        }
        assert.fail('Watch did not reach the expected build\n' + stderr);
    };
    try {
        await until(() => existsSync(join(dir, out, '.stamp')));
        const first = stamp();
        assert.ok(first && readFileSync(page, 'utf8').includes('data-stamp="' + first + '"'));
        await check({first, page, stamp, until, errors: () => stderr});
    } finally {
        if (child.exitCode === null && child.signalCode === null) {
            const closed = once(child, 'close');
            child.kill();
            await closed;
        }
    }
}

test('watch refreshes a successful build, ignores staged output and recovers from errors', async t => {
    const app = fixture(t);
    const {dir} = app;
    const out = 'Sources/preview';
    const input = join(dir, 'Sources/input.swift');
    await watchBuilds(app, out, ['--dual-gpu'], async ({first, page, stamp, until, errors}) => {
        writeFileSync(join(dir, out, 'generated.swift'), '// output');
        await delay(1200);
        assert.equal(stamp(), first);
        // Fail the next Swift invocation, leaving the previous page available.
        writeFileSync(join(dir, 'swift'), '#!/bin/sh\nexit 1\n');
        writeFileSync(input, '// bad');
        await until(() => errors().includes('Build failed.'));
        assert.equal(stamp(), first);
        writeFileSync(join(dir, 'swift'), '#!/bin/sh\npwd\n');
        rmSync(input);
        await until(() => stamp() !== first);
        assert.ok(readFileSync(page, 'utf8').includes('data-stamp="' + stamp() + '"'));
    });
});

test('watch follows SwiftPM target paths and local packages through forwarded options', async t => {
    const fixtureApp = fixture(t);
    const {dir} = fixtureApp;
    const client = join(dir, 'external app');
    const lib = join(dir, 'local lib');
    const scratch = join(client, 'App', 'scratch');
    for (const folder of [scratch, join(lib, 'LibSrc')]) mkdirSync(folder, {recursive: true});
    // The mock Swift executable returns these manifests for dump-package.
    const manifest = path => writeFileSync(join(client, 'Package.swift'), JSON.stringify({
        dependencies: [{fileSystem: [{path: lib}]}], targets: [{type: 'executable', path}],
    }));
    manifest('App');
    writeFileSync(join(lib, 'Package.swift'), JSON.stringify({targets: [{path: 'LibSrc'}]}));
    const args = ['--', '--package-path', client, '--scratch-path=' + scratch];
    await watchBuilds(fixtureApp, 'dist', args, async ({first, stamp, until}) => {
        writeFileSync(join(scratch, 'generated.swift'), '// build output');
        await delay(1200);
        assert.equal(stamp(), first);
        async function rebuild(change) {
            const previous = stamp();
            change();
            await until(() => stamp() !== previous);
        }
        await rebuild(() => writeFileSync(join(client, 'App/main.swift'), '// app'));
        await rebuild(() => writeFileSync(join(lib, 'LibSrc/file.swift'), '// lib'));
        await rebuild(() => manifest('Renamed'));
        await rebuild(() => {
            mkdirSync(join(client, 'Renamed'));
            writeFileSync(join(client, 'Renamed/main.swift'), '// renamed');
        });
    });
});

test('a preserved page loads the current build and only reloads on a later build', async t => {
    const app = fixture(t);
    const {dir, run, text} = app;
    const out = 'dist';
    let custom;
    await watchBuilds(app, out, ['--dual-gpu'], async ({first, page, stamp, until}) => {
        custom = text('dist/index.html').replace(/<!-- generated by Swift Rune.*-->/, '');
        writeFileSync(page, custom);
        writeFileSync(join(dir, 'Sources/input.swift'), '// edited');
        await until(() => stamp() !== first);
        assert.equal(text('dist/index.html'), custom);
    });
    const token = text('dist/.stamp').trim();
    // Run the actual module with an authored page and a deterministic clock.
    copyFileSync(new URL('../Sources/Rune/Resources/Web/rune-web-start.mjs', import.meta.url),
                 join(dir, 'dist/Web/rune-web-start.mjs'));
    writeFileSync(join(dir, 'dist/Web/rune-web-wasi.mjs'), 'export function createRuneWasi() {}');
    writeFileSync(join(dir, 'dist/web-loader.mjs'),
        'export function bootRune({cacheBust}) { globalThis.loaded = cacheBust; }');
    const launch = spawnSync(process.execPath, ['--input-type=module', '-e', `
        import assert from 'node:assert/strict';
        const old = "${custom.match(/data-stamp="([^"]*)"/)[1]}";
        const live = "${token}";
        let current = live, tick, saved = 0, reloaded = 0;
        globalThis.document = {
            querySelector() { return {dataset: {product: 'sample', dual: 'true', stamp: old}}; },
            getElementById() { return null; },
        };
        globalThis.window = {__runeDevSave() { saved++; }};
        globalThis.location = {reload() { reloaded++; }};
        globalThis.fetch = async () => ({ok: true, text: async () => current});
        globalThis.setTimeout = f => { tick = f; };
        await import('./dist/Web/rune-web-start.mjs');
        assert.equal(globalThis.loaded, live);
        await tick();
        assert.equal(reloaded, 0);
        current = '100000-25-338';
        await tick();
        assert.equal(saved, 1);
        assert.equal(reloaded, 1);
    `], {cwd: dir, encoding: 'utf8'});
    assert.equal(launch.status, 0, launch.stderr);
    const normal = run('--out', out, '--dual-gpu', '--no-html');
    assert.equal(normal.status, 0, normal.stderr);
    assert.equal(text('dist/index.html'), custom);
    assert.equal(existsSync(join(dir, out, '.stamp')), false);
});
