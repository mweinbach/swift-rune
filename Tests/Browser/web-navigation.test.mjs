import assert from 'node:assert/strict';
import test from 'node:test';
import {mountRuneNavigation, currentUrl, pushUrl, replaceUrl, historyImport} from '../../Sources/Rune/Resources/Web/rune-web-navigation.mjs';

class Target extends EventTarget {
    subscriptions = new Map();
    addEventListener(name, fn) {
        this.subscriptions.set(name, this.count(name) + 1);
        super.addEventListener(name, fn);
    }
    removeEventListener(name, fn) {
        this.subscriptions.set(name, this.count(name) - 1);
        super.removeEventListener(name, fn);
    }
    count(name) { return this.subscriptions.get(name) ?? 0; }
}
function page() {
    const win = new Target();
    win.location = new URL('https://app.example/docs/start#title');
    win.navigator = {onLine:true, connection:Object.assign(new Target(), {type:'wifi', saveData:false})};
    const calls = [];
    for (const method of ['pushState', 'replaceState']) {
        win.history ??= {};
        win.history[method] = (state, title, href) => {
            calls.push({method, state, title, href});
            win.location.href = href;
        };
    }
    return {win, calls};
}
function mount(win, callback = () => {}) {
    const events = [];
    const effects = [];
    const connection = mountRuneNavigation(win, event => {
        events.push(event);
        callback(event, effects);
    }, () => effects.shift());
    return {...connection, events, apply(effect) { effects.push(effect); connection.sync(); }};
}
const at = event => event.kind === 'browserURL';
const urls = source => source.events.filter(at).map(event => [event.text, event.navigation]);

test('programmatic and user navigation share one location with every mounted island', () => {
    const {win, calls} = page();
    const a = mount(win);
    const b = mount(win);
    assert.equal(win.count('popstate'), 1);
    assert.equal(win.count('hashchange'), 1);
    a.apply({history:[{action:'push', url:'../notes/7'}, {action:'replace', url:'?tab=edit#bio'}]});
    assert.deepEqual(calls.map(c => c.method), ['pushState', 'replaceState']);
    assert.deepEqual(urls(a), [
        ['https://app.example/docs/start#title', false],
        ['https://app.example/notes/7', false],
        ['https://app.example/notes/7?tab=edit#bio', false]
    ]);
    assert.deepEqual(urls(a), urls(b));
    win.dispatchEvent(new Event('popstate'));
    assert.equal(urls(b).length, 3);
    win.location.href = 'https://app.example/docs/start#heading';
    win.dispatchEvent(new Event('popstate'));
    win.dispatchEvent(new Event('hashchange'));
    assert.deepEqual(urls(a).at(-1), [win.location.href, true]);
    assert.equal(urls(a).length, 4);
    assert.deepEqual(urls(a), urls(b));
    a.dispose();
    pushUrl('#new', win);
    replaceUrl('next', win);
    assert.equal(urls(a).length, 4);
    assert.equal(urls(b).length, 6);
    b.dispose();
    assert.equal(win.count('popstate'), 0);
    assert.equal(win.count('hashchange'), 0);
});

test('a hook redirect during popstate is delivered to all islands in order', () => {
    const {win} = page();
    const a = mount(win, (event, queue) => {
        if (at(event) && event.navigation) queue.push({history:[{action:'replace',url:'/canonical'}]});
    });
    const b = mount(win);
    win.location.pathname = '/legacy';
    win.dispatchEvent(new Event('popstate'));
    assert.deepEqual(urls(a), urls(b));
    assert.deepEqual(urls(b).slice(-2), [
        ['https://app.example/legacy#title', true],
        ['https://app.example/canonical', false]
    ]);
    win.dispatchEvent(new Event('hashchange'));
    assert.equal(urls(b).length, 3);
    a.dispose(); b.dispose();
});

test('cross-origin, unsupported schemes and restricted history never publish a new location', () => {
    const {win, calls} = page();
    const source = mount(win);
    const initial = currentUrl(win);
    for (const url of ['mailto:person@example.com', 'javascript:alert(1)', 'https://bad.example', '//bad.example',
                       'http://app.example/path', 'https://app.example:8080', 'https://app.example@evil.example']) {
        assert.throws(() => pushUrl(url, win));
    }
    win.history.pushState = () => { throw new DOMException('Denied', 'SecurityError'); };
    source.apply({history:[{action:'push',url:'/rejected'}]});
    assert.equal(currentUrl(win), initial);
    assert.equal(urls(source).length, 1);
    assert.equal(calls.length, 0);
    source.dispose();
});

test('dirty prompts are opt-in, shared, removable and independent from pagehide', () => {
    const {win} = page();
    const a = mount(win), b = mount(win);
    const prompt = () => win.dispatchEvent(new Event('beforeunload', {cancelable:true}));
    assert.equal(win.count('beforeunload'), 0);
    assert.ok(prompt());
    a.apply({confirmLeave:true});
    b.apply({confirmLeave:true});
    assert.equal(win.count('beforeunload'), 1);
    assert.equal(prompt(), false);
    assert.ok(!a.events.some(e => e.kind === 'pagehide'));
    a.apply({confirmLeave:false});
    assert.equal(prompt(), false);
    b.dispose();
    assert.equal(prompt(), true);
    win.dispatchEvent(new Event('pagehide'));
    win.dispatchEvent(Object.assign(new Event('pageshow'), {persisted:true}));
    assert.deepEqual(a.events.filter(e => e.kind.startsWith('page')), [{kind:'pagehide'}, {kind:'pageshow', persisted:true}]);
    assert.ok(!b.events.some(e => e.kind === 'pagehide'));
    a.dispose(); a.dispose();
    assert.ok([...win.subscriptions.values()].every(count => count === 0));
});

test('network changes honor the owning window, optional connection and listener cleanup', () => {
    const {win} = page();
    const connection = win.navigator.connection;
    const a = mount(win);
    assert.deepEqual(a.events.at(-1), {kind:'network', online:true, connection:'wifi', saveData:false});
    connection.type = 'cellular';
    connection.saveData = true;
    connection.dispatchEvent(new Event('change'));
    assert.deepEqual(a.events.at(-1), {kind:'network', online:true, connection:'cellular', saveData:true});
    win.navigator.onLine = false;
    win.dispatchEvent(new Event('offline'));
    assert.equal(a.events.at(-1).online, false);
    a.dispose();
    assert.equal(connection.count('change'), 0);
    Object.defineProperty(win, 'navigator', {get() { throw new Error('restricted'); }});
    const other = mount(win);
    assert.deepEqual(other.events.at(-1), {kind:'network', online:true, connection:null, saveData:false});
    other.dispose();
});

test('synchronous WASI history writes defer sibling sync and never partially fill the read buffer', async () => {
    const {win} = page();
    const a = mount(win), b = mount(win);
    const buf = new Uint8Array(1024);
    function write(op, path) {
        const size = new TextEncoder().encodeInto(path, buf).written;
        return historyImport(win, buf.buffer, op, 0, size, 0, 0);
    }
    assert.equal(write(1, '../docs/next'), 1);
    assert.equal(write(2, '?query=ok#heading'), 1);
    assert.equal(write(2, 'https://elsewhere.example/'), 0);
    assert.equal(urls(a).length, 1);
    const size = historyImport(win, buf.buffer, 0, 0, 0, 0, 0);
    buf.fill(0);
    assert.equal(historyImport(win, buf.buffer, 0, 0, 0, 0, size - 1), size);
    assert.ok(buf.every(b => b === 0));
    assert.equal(historyImport(win, buf.buffer, 0, 0, 0, 0, size), size);
    assert.equal(new TextDecoder().decode(buf.subarray(0, size)), win.location.href);
    await Promise.resolve();
    assert.deepEqual(urls(a).at(-1), [win.location.href, false]);
    assert.equal(urls(a).length, 2);
    assert.deepEqual(urls(a), urls(b));
    a.dispose(); b.dispose();
});
