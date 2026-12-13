// Node 22+ and Chrome/Chromium. Compiled Swift fixtures use @bjorn3/browser_wasi_shim.
import { createServer } from 'node:http';
import { createHash } from 'node:crypto';
import { createReadStream } from 'node:fs';
import { access, mkdtemp, readFile, readdir, rm, stat } from 'node:fs/promises';
import { spawn } from 'node:child_process';
import { once } from 'node:events';
import { tmpdir } from 'node:os';
import { basename, dirname, extname, join, normalize, resolve, sep } from 'node:path';
import { fileURLToPath } from 'node:url';
import { parseArgs } from 'node:util';
import { setTimeout as delay } from 'node:timers/promises';

const { values: args } = parseArgs({ options: {
    chrome: { type: 'string' }, wasm: { type: 'string' }, 'web-hello-wasm': { type: 'string' }, 'image-wasm': { type: 'string' }, 'image-page-wasm': { type: 'string' }, 'video-wasm': { type: 'string' }, 'recorder-wasm': { type: 'string' }, 'surface-wasm': { type: 'string' },
    'playground-wasm': { type: 'string' }, 'panel-wasm': { type: 'string' }, 'embed-wasm': { type: 'string' }, 'wake-wasm': { type: 'string' }, 'worker-wasm': { type: 'string' }, 'diagnostics-wasm': { type: 'string' }, 'spell-wasm': { type: 'string' }, 'sketch-wasm': { type: 'string' }, 'wasi-shim': { type: 'string' },
    'dual-dir': { type: 'string' }, 'standalone-dir': { type: 'string' }, angle: { type: 'string' }, 'device-scale': { type: 'string' }, fixture: { type: 'string' },
    'demo-wasm': { type: 'string' }, 'demo-scene': { type: 'string' }, 'showcase-wasm': { type: 'string' },
    webgpu: { type: 'boolean' }, 'www-wasm': { type: 'string' }, 'table-wasm': { type: 'string' },
    'tree-wasm': { type: 'string' }, 'diff-wasm': { type: 'string' }, 'math-wasm': { type: 'string' }, 'compare-accessibility': { type: 'boolean' },
    'wheel-delta': { type: 'string' }, steps: { type: 'string' }, 'timeout-ms': { type: 'string' }
} });
const timeoutMs = args['timeout-ms'] === undefined ? null : Number(args['timeout-ms']);
if (timeoutMs !== null && (!Number.isInteger(timeoutMs) || timeoutMs < 1 || timeoutMs > 0x7fffffff)) {
    throw Error('--timeout-ms must be a positive integer that fits a Node timer');
}
const deviceScale = Number(args['device-scale'] ?? 2);
if (!Number.isFinite(deviceScale) || deviceScale <= 0) throw Error('--device-scale must be a positive number');
const fixtures = dirname(fileURLToPath(import.meta.url));
const resources = resolve(fixtures, '../../Sources/Rune/Resources');
const shaderTypes = { '.html': 'text/html', '.js': 'text/javascript', '.mjs': 'text/javascript',
    '.wasm': 'application/wasm', '.vtt': 'text/vtt', '.ttf': 'font/ttf', '.woff2': 'font/woff2' };
const largeViews = ['table', 'tree'].filter(name => args[name + '-wasm']);
const reactors = [args['showcase-wasm'], args['demo-wasm'], args['dual-dir'], args.wasm, args['web-hello-wasm'], args['panel-wasm'], args['embed-wasm'], args['wake-wasm'], args['worker-wasm'], args['diagnostics-wasm'], args['www-wasm'], args['diff-wasm'], args['math-wasm'], ...largeViews.map(name => args[name + '-wasm']), args['image-page-wasm'], args['image-wasm'], args['video-wasm'], args['recorder-wasm'], args['surface-wasm'], args['playground-wasm'], args['sketch-wasm'], args['spell-wasm']].filter(Boolean);
if (Boolean(reactors.length) !== Boolean(args['wasi-shim'])) throw Error('Supply --wasi-shim with a compiled WASI fixture');
if (reactors.length) await Promise.all([...reactors, join(args['wasi-shim'], 'index.js')].map(path => access(path)));
if (args['standalone-dir']) await access(join(args['standalone-dir'], 'index.html'));
const files = await readdir(fixtures);
if (!args.fixture) {
    const tests = files.filter(name => name.endsWith('.test.mjs')).map(name => join(fixtures, name));
    if (tests.length) {
        const child = spawn(process.execPath, ['--test', ...tests], { stdio: 'inherit' });
        const [code] = await once(child, 'exit');
        if (code !== 0) process.exitCode = 1;
    }
}
const pages = files.filter(name => name.endsWith('.html') && (!['hello-wasi.html', 'cpu-damage-wasi.html'].includes(name) || args.wasm)
        && (name !== 'document-wasi.html' || args['www-wasm']) && (name !== 'large-view-wasi.html' || largeViews.length)
        && (name !== 'web-showcase-wasi.html' || args['showcase-wasm'])
        && (name !== 'webgpu-demo-wasi.html' || args['demo-wasm'])
        && (name !== 'dual-gpu-wasi.html' || args['dual-dir'])
        && (name !== 'standalone-wasi.html' || args['standalone-dir'])
        && (name !== 'diff-scroll-wasi.html' || args['diff-wasm'])
        && (name !== 'math-wasi.html' || args['math-wasm'])
        && (name !== 'diagnostics-wasi.html' || args['diagnostics-wasm'])
        && (name !== 'panel-wasi.html' || args['panel-wasm'])
        && (!['web-hello-proofs-wasi.html', 'pose-proof-wasi.html', 'retained-scroll-wasi.html', 'loop-only-wasi.html', 'in-canvas-wasi.html', 'islands-wasi.html', 'turns-wasi.html', 'share-wasi.html', 'capture-wasi.html', 'clipboard-wasi.html', 'outlines-wasi.html', 'startup-wasi.html', 'live-wake-wasi.html', 'browser-host-wasi.html', 'dev-state-wasi.html'].includes(name) || args['web-hello-wasm'])
        && (name !== 'embed-wasi.html' || args['embed-wasm'])
        && (name !== 'worker-wasi.html' || args['worker-wasm'])
        && (!['highlights-wasi.html', 'mermaid-wasi.html'].includes(name) || args['worker-wasm'])
        && (name !== 'wake-wasi.html' || args['wake-wasm']) && (name !== 'spell-wasi.html' || args['spell-wasm'])
        && (name !== 'video-wasi.html' || args['video-wasm'])
        && (name !== 'recorder-wasi.html' || args['recorder-wasm'])
        && (name !== 'surface-wasi.html' || args['surface-wasm'])
        && (name !== 'playground-wasi.html' || args['playground-wasm'])
        && (name !== 'image-pages-wasi.html' || args['image-page-wasm']) && (name !== 'image-wasi.html' || args['image-wasm']) && (name !== 'sketch-wasi.html' || args['sketch-wasm']))
    .filter(name => !name.startsWith('webgpu-') || args.webgpu || args.fixture)
    .filter(name => !args.fixture || basename(name, '.html') === args.fixture).sort();
if (!pages.length) throw Error('No matching fixtures');

async function chromium() {
    if (args.chrome || process.env.CHROME_BIN) return args.chrome || process.env.CHROME_BIN;
    const defaults = {
        darwin: ['/Applications/Google Chrome.app/Contents/MacOS/Google Chrome',
            '/Applications/Chromium.app/Contents/MacOS/Chromium'],
        win32: [join(process.env.ProgramFiles || '', 'Google/Chrome/Application/chrome.exe'),
            join(process.env['ProgramFiles(x86)'] || '', 'Microsoft/Edge/Application/msedge.exe')],
        linux: ['/usr/bin/google-chrome', '/usr/bin/chromium', '/usr/bin/chromium-browser']
    };
    for (const path of defaults[process.platform] ?? []) { try { await access(path); return path; } catch {} }
    throw Error('Set CHROME_BIN or --chrome to an installed browser executable');
}

function asset(path) {
    if (path === '/__rune/ElementShaderGLSL.swift') return resolve(resources, '../Render/ElementShaderGLSL.swift');
    if (path === '/__rune/ElementShaderMSL.swift') return resolve(resources, '../Render/ElementShaderMSL.swift');
    if (path === '/__rune/app.wasm') return args.wasm;
    if (path === '/__rune/showcase.wasm') return args['showcase-wasm'];
    if (path === '/__rune/demo.wasm') return args['demo-wasm'];
    if (path === '/__rune/web-hello.wasm') return args['web-hello-wasm'];
    if (path === '/__rune/panel.wasm') return args['panel-wasm'];
    if (path === '/__rune/embed.wasm') return args['embed-wasm'];
    if (path === '/__rune/worker.wasm') return args['worker-wasm'];
    if (path === '/Tests/Browser/mermaid.wasm') return resolve(resources, '../../../scripts/mermaid/mermaid.wasm');
    if (path === '/Tests/Browser/highlights.wasm') return resolve(resources, '../../../scripts/highlights/highlights.wasm');
    if (path === '/__rune/wake.wasm') return args['wake-wasm'];
    if (path === '/__rune/diagnostics.wasm') return args['diagnostics-wasm'];
    if (path === '/__rune/image-pages.wasm') return args['image-page-wasm'];
    if (path === '/__rune/video.wasm') return args['video-wasm'];
    if (path === '/__rune/recorder.wasm') return args['recorder-wasm'];
    if (path === '/__rune/surface.wasm') return args['surface-wasm'];
    if (path === '/__rune/playground.wasm') return args['playground-wasm'];
    if (path === '/__rune/image.wasm') return args['image-wasm'];
    if (path === '/Sources/Rune/Resources/spell.wasm') return resolve(resources, 'Web/rune-spellbook.wasm');
    if (path === '/__rune/spell.wasm') return args['spell-wasm'];
    if (path === '/__rune/www.wasm') return args['www-wasm'];
    if (path === '/__rune/diff.wasm') return args['diff-wasm'];
    if (path === '/__rune/math.wasm') return args['math-wasm'];
    if (path === '/Tests/Browser/math/ratex-math.wasm.deflate' || path === '/Tests/Browser/math/katex-fonts.pack.deflate') {
        return resolve(resources, '../../RuneKit/Resources/Math', basename(path));
    }
    for (const name of largeViews) if (path === '/__rune/' + name + '.wasm') return args[name + '-wasm'];
    if (path === '/__rune/sketch.wasm') return args['sketch-wasm'];
    for (const [prefix, dir] of [['/Tests/Browser/', fixtures], ['/Sources/Rune/Resources/', resources],
        ['/__rune/standalone/', args['standalone-dir']],
        ['/__rune/dual/', args['dual-dir']], ['/__rune/shim/', args['wasi-shim']]]) {
        if (!dir || !path.startsWith(prefix)) continue;
        const base = resolve(dir);
        const result = resolve(base, normalize(path.slice(prefix.length)));
        if (result.startsWith(base + sep)) return result;
    }
}

const exe = await chromium();
const profile = await mkdtemp(join(tmpdir(), 'rune-browser-'));
const server = createServer(async (req, res) => {
    try {
        const file = asset(decodeURIComponent(new URL(req.url, 'http://localhost').pathname));
        if (!file || !(await stat(file)).isFile()) throw Error();
        res.writeHead(200, { 'Content-Type': shaderTypes[extname(file)] ?? 'application/octet-stream' });
        createReadStream(file).on('error', () => res.destroy()).pipe(res);
    } catch { res.writeHead(404).end(); }
});
server.listen(0, '127.0.0.1');
await once(server, 'listening');
const site = 'http://127.0.0.1:' + server.address().port;
const flags = ['--headless', '--no-first-run', '--no-default-browser-check', '--disable-extensions',
    '--window-size=1000,1000', '--remote-debugging-port=0', '--user-data-dir=' + profile];
if (args.angle) flags.push('--use-gl=angle', '--use-angle=' + args.angle);
if (args.angle === 'swiftshader') {
    flags.push('--enable-unsafe-swiftshader');
    if (args.webgpu) {
        flags.push('--enable-unsafe-webgpu');
        // On Linux the compositor needs the same Vulkan driver as WebGPU to
        // allocate shared swap-chain images and allow 2D canvas readbacks.
        if (process.platform === 'linux') flags.push('--enable-features=Vulkan', '--use-vulkan=swiftshader');
    }
}
if (args['device-scale']) flags.push('--force-device-scale-factor=' + args['device-scale']);
const browser = spawn(exe, [...flags, 'about:blank'], { stdio: 'ignore' });
let launchError;
browser.once('error', e => { launchError = e; });

function debugClient(ws) {
    let seq = 0;
    const pending = new Map();
    ws.addEventListener('message', event => {
        const m = JSON.parse(event.data);
        const call = pending.get(m.id);
        if (!call) return;
        pending.delete(m.id);
        clearTimeout(call.timeout);
        if (m.error) call.reject(Error(m.error.message)); else call.resolve(m.result);
    });
    ws.addEventListener('close', () => {
        for (const call of pending.values()) { clearTimeout(call.timeout); call.reject(Error('Browser tab closed')); }
        pending.clear();
    });
    return (method, params = {}, timeoutMs = 30_000) => new Promise((resolve, reject) => {
        const id = ++seq;
        const timeout = setTimeout(() => { pending.delete(id); reject(Error('Timed out in ' + method)); }, timeoutMs);
        pending.set(id, { resolve, reject, timeout });
        ws.send(JSON.stringify({ id, method, params }));
    });
}

async function fixture(debug, page, options) {
    const query = new URLSearchParams(options ?? {});
    if (page === 'image-pages.html' && (args.webgpu || args.fixture)) query.set('webgpu', '1');
    if (page === 'webgpu-demo-wasi.html') query.set('scene', args['demo-scene'] ?? 'fire');
    const diff = page === 'diff-scroll-wasi.html';
    if (diff) {
        if (args['device-scale'] !== undefined) query.set('scale', String(deviceScale));
        if (args['wheel-delta'] !== undefined) query.set('delta', args['wheel-delta']);
        if (args.steps !== undefined) query.set('steps', args.steps);
    }
    const targetURL = site + '/Tests/Browser/' + page + (query.size ? '?' + query : '');
    const target = await (await fetch(debug + '/json/new?' + encodeURIComponent('about:blank'), { method: 'PUT' })).json();
    const ws = new WebSocket(target.webSocketDebuggerUrl);
    try {
        await once(ws, 'open');
        const command = debugClient(ws);
        // New tabs can already be visible while the previous fixture still
        // owns browser focus. Chromium suppresses real blur events in that
        // interval even if document.activeElement is the editor.
        await command('Page.bringToFront');
        if (diff) {
            await command('Emulation.setDeviceMetricsOverride', { width: 1200, height: 900, deviceScaleFactor: deviceScale, mobile: false });
            await command('Emulation.setEmulatedMedia', { features: [{ name: 'prefers-color-scheme', value: 'dark' }] });
        }
        await command('Page.navigate', { url: targetURL });
        const verify = page === 'hello-wasi.html' ? (await import('./hello-accessibility.mjs')).verifyHelloAccessibility : null;
        // The upload oracle reads each frame back twice on both graphics
        // APIs. With software adapters the comparisons all run on the CPU.
        const softwareReadback = args.angle === 'swiftshader' &&
            ['webgpu-instance-uploads.html', 'webgpu-exhaustion.html', 'pose-proof-wasi.html'].includes(page);
        const until = Date.now() + (timeoutMs ?? (diff || softwareReadback ? 300_000 : 90_000));
        const read = async expression => {
            // Synchronous WebGL shader compilation or a pixel readback can
            // block the renderer thread. Use the same deadline as the fixture.
            const response = await command('Runtime.evaluate', { expression, returnByValue: true },
                Math.max(1, until - Date.now()));
            if (response.exceptionDetails) throw Error(response.exceptionDetails.text);
            return response.result.value;
        };
        let clicked = false, last, lastMove;
        while (Date.now() < until) {
            last = await read("document.querySelector('#result')?.textContent");
            if (last?.startsWith('PASS') || last?.startsWith('{"passed":true')) {
                if (verify) await verify(command, true);
                console.log(query.size ? page + ' (' + [...query.values()].join(', ') + ')' : page, last);
                return page === 'large-view-wasi.html' ? JSON.parse(last.slice(5)) : null;
            }
            if (/^(FAIL|Error|TypeError|RangeError|ReferenceError)/.test(last)) throw Error(last);
            if (diff && last?.startsWith('Scrolling from ') && last !== lastMove) {
                lastMove = last;
                console.log(page, last);
            }
            if (diff && last?.startsWith('Capture diff endpoint') && last !== lastMove) {
                lastMove = last;
                const { data } = await command('Page.captureScreenshot', { format: 'png' },
                    Math.max(1, until - Date.now()));
                const hash = createHash('sha256').update(Buffer.from(data, 'base64')).digest('hex');
                await read('window.runeDiffScreenshot(' + JSON.stringify(hash) + ')');
            }
            if ((diff || page === 'sketch-wasi.html') && last?.startsWith('Move pointer') && last !== lastMove) {
                lastMove = last;
                const point = await read('window.runeMove');
                await command('Input.dispatchMouseEvent', { ...point, type: 'mouseMoved' });
            }
            if ((page === 'host-tab.html' || page === 'turns-wasi.html') && last?.startsWith('Press ') && last !== lastMove) {
                lastMove = last;
                const key = last.includes('Escape') ? 'Escape' : 'Tab';
                const info = { key, code: key, windowsVirtualKeyCode: key === 'Tab' ? 9 : 27,
                    modifiers: last.includes('Shift') ? 8 : 0 };
                await command('Input.dispatchKeyEvent', { type: 'rawKeyDown', ...info });
                await command('Input.dispatchKeyEvent', { type: 'keyUp', ...info });
            }
            if (page === 'window-environment.html' && last !== lastMove) {
                lastMove = last;
                if (last === 'Apply system safe area') {
                    await command('Emulation.setSafeAreaInsetsOverride', {insets:{top:31, right:11, bottom:17, left:7}});
                } else if (last === 'Zoom visual viewport') {
                    await command('Emulation.setPageScaleFactor', {pageScaleFactor:2});
                }
            }
            if (page === 'spell-wasi.html' && last?.startsWith('Open spelling menu for ') && last !== lastMove) {
                lastMove = last;
                const point = await read('window.runeSpellPoint');
                await command('Input.dispatchMouseEvent', { ...point, type: 'mouseMoved' });
                await command('Input.dispatchMouseEvent', { ...point, type: 'mousePressed', button: 'right', buttons: 2, clickCount: 1 });
                await command('Input.dispatchMouseEvent', { ...point, type: 'mouseReleased', button: 'right', clickCount: 1 });
            }
            if (page === 'hello-wasi.html' && last === 'Click the Lights switch' && !clicked) {
                await verify(command, false);
                const point = await read('window.runeClick');
                await command('Input.dispatchMouseEvent', { ...point, type: 'mouseMoved' });
                await command('Input.dispatchMouseEvent', { ...point, type: 'mousePressed', button: 'left', buttons: 1, clickCount: 1 });
                await command('Input.dispatchMouseEvent', { ...point, type: 'mouseReleased', button: 'left', clickCount: 1 });
                clicked = true;
            }
            await delay(diff && last?.startsWith('Scrolling') ? 1000 : 80);
        }
        throw Error('Timed out: ' + (last || 'module did not start'));
    } finally {
        ws.close();
        await fetch(debug + '/json/close/' + target.id).catch(() => {});
    }
}

try {
    let port;
    for (const until = Date.now() + 15_000; !port && Date.now() < until;) {
        if (launchError) throw launchError;
        if (browser.exitCode !== null) throw Error('Chrome exited with ' + browser.exitCode);
        try { port = (await readFile(join(profile, 'DevToolsActivePort'), 'utf8')).split('\n')[0]; } catch { await delay(80); }
    }
    if (!port) throw Error('Chrome debugging port did not open');
    for (const page of pages) {
        const cases = page === 'large-view-wasi.html' ? largeViews.flatMap(view =>
            args['compare-accessibility'] ? [{ view, accessibility: 'full' }, { view, accessibility: 'incremental' }] : [{ view }])
            : page === 'shader-variants.html' ? ['classic', 'outline', 'surfaces', 'boxes', 'glyphs'].map(group => ({ group }))
            : page === 'dual-gpu-wasi.html' ? [{ backend: 'webgl' }, ...(args.webgpu ? [{ backend: 'webgpu' }] : [])]
            : page === 'spell-wasi.html' && args.webgpu ? [{ backend: 'cpu' }, { backend: 'webgpu' }]
            : (page === 'wake-wasi.html' || page === 'surface-wasi.html' || page === 'playground-wasi.html' || page === 'capture-wasi.html' || page === 'in-canvas-wasi.html' || page === 'islands-wasi.html') ? [{ backend: 'cpu' }, { backend: 'webgl2' }, ...(args.webgpu ? [{ backend: 'webgpu' }] : [])]
            : page === 'image-pages-wasi.html' ? [{ backend: 'webgl2' }, { backend: 'webgl2', legacy: '1' },
                ...(args.webgpu ? [{ backend: 'webgpu' }] : [])]
            : (page === 'hello-wasi.html' || page === 'video-wasi.html' || page === 'pose-proof-wasi.html' || page === 'retained-scroll-wasi.html' || page === 'loop-only-wasi.html' || page === 'outlines-wasi.html' || page === 'document-wasi.html') && args.webgpu
                ? [{ backend: 'webgl2' }, { backend: 'webgpu' }] : [undefined];
        const fullSnapshots = new Map();
        for (const options of cases) {
            try {
                const measured = await fixture('http://127.0.0.1:' + port, page, options);
                if (measured?.accessibility === 'full') fullSnapshots.set(measured.view, measured);
                if (measured?.accessibility === 'incremental') {
                    const full = fullSnapshots.get(measured.view);
                    if (full?.accessibilityHash !== measured.accessibilityHash) {
                        throw Error('Final accessible tree differs between full and incremental scrolls');
                    }
                    if (full.initialPixelHash !== measured.initialPixelHash || full.finalPixelHash !== measured.finalPixelHash) {
                        throw Error('Canvas pixels differ between full and incremental scrolls');
                    }
                }
            }
            catch (error) { console.error(page, options ?? '', error.message); process.exitCode = 1; }
        }
    }
} finally {
    const stopped = browser.exitCode !== null || launchError ? Promise.resolve() : once(browser, 'exit');
    browser.kill();
    server.closeAllConnections();
    server.close();
    await stopped;
    await rm(profile, { recursive: true, force: true, maxRetries: 3, retryDelay: 100 });
}
