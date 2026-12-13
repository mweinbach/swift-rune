import assert from 'node:assert/strict';
import test from 'node:test';
import { createRuneTextImports } from '../../Sources/Rune/Resources/Web/rune-web-text.mjs';
import { disposeRuneNotifications } from '../../Sources/Rune/Resources/Web/rune-web-notifications.mjs';

const tick = () => new Promise(resolve => setImmediate(resolve));

function browser() {
    const memory = new WebAssembly.Memory({ initial: 1 });
    const calls = [], notifications = [], timers = new Map(), revoked = [], blobs = [];
    let focused = false, prompted = 0;
    const doc = { visibilityState: 'visible', hasFocus: () => focused };
    const page = doc.defaultView = {
        document: doc, isSecureContext: true,
        Notification: class {
            static permission = 'granted';
            static async requestPermission() { prompted++; return this.permission = 'granted'; }
            constructor(title, options) {
                this.title = title;
                this.options = options;
                this.closes = 0;
                notifications.push(this);
            }
            close() { this.closes++; this.onclose?.(); }
        },
        focus() { focused = true; },
        setTimeout(cb, ms) { timers.set(cb, ms); return cb; },
        clearTimeout(cb) { timers.delete(cb); },
        Blob, URL: {
            createObjectURL(blob) { blobs.push(blob); return 'blob:' + blobs.length; },
            revokeObjectURL(url) { revoked.push(url); }
        }
    };
    const imports = createRuneTextImports(() => memory, doc, [], undefined, false, undefined,
        (kind, token, status, count) => {
            if (kind === 0) { calls.push([kind, token, status, count]); return; }
            // Allocating the Swift response may replace memory.buffer.
            memory.grow(1);
            assert.equal(imports.notificationsRead(1024, count + 1), 0);
            assert.equal(imports.notificationsRead(1024, count), 1);
            const data = new Uint8Array(memory.buffer, 1024, count);
            assert.equal(imports.notificationsRead(1024, count), 0);
            calls.push([kind, token, JSON.parse(new TextDecoder().decode(data))]);
        });
    const send = (op, message, token = 0, icon = [], image = []) => {
        const data = message === undefined ? [] : new TextEncoder().encode(JSON.stringify(message));
        let start = 16;
        const copy = bytes => {
            const at = start;
            new Uint8Array(memory.buffer, at, bytes.length).set(bytes);
            start += bytes.length;
            return [at, bytes.length];
        };
        return imports.notifications(op, token, ...copy(data), ...copy(icon), ...copy(image));
    };
    const post = (id, group, options, ...extra) => send(5, {
        id, group, title: id + ' title', tag: group || id || undefined,
        info: [], silent: false, requireInteraction: false, ...options
    }, 0, ...extra);
    return { page, doc, post, send, calls, prompted: () => prompted, notifications,
        timers, revoked, blobs, dispose: () => disposeRuneNotifications(memory) };
}

test('availability needs a secure context and live constructor, focus needs both page signals', () => {
    const { doc, page, send, post } = browser();
    assert.equal(send(0), 1);
    assert.equal(send(1), 0);
    assert.equal(send(2), 1);
    assert.equal(send(1), 1);
    doc.visibilityState = 'hidden';
    assert.equal(send(1), 0);
    for (const secure of [false, undefined, 1]) {
        page.isSecureContext = secure;
        assert.equal(send(0), 0);
        assert.equal(send(3), 0);
        assert.equal(send(4), 0);
        assert.equal(post('test'), 0);
    }
    page.isSecureContext = true;
    Object.defineProperty(page, 'Notification', { get() { throw Error('unavailable'); } });
    assert.equal(send(0), 0);
    assert.equal(send(3), 0);
});

test('posting never prompts, explicit permission reports only transitions', async () => {
    const { page, post, send, calls, prompted } = browser();
    for (const [value, expected] of [['denied', 2], ['default', 3], ['other', 0]]) {
        page.Notification.permission = value;
        assert.equal(send(3), expected);
        assert.equal(post('pending'), 0);
    }
    assert.equal(prompted(), 0);
    assert.equal(send(4, undefined, 33), 1);
    await tick();
    assert.equal(prompted(), 1);
    assert.deepEqual(calls.shift(), [0, 33, 1, 1]);
    page.Notification.requestPermission = () => Promise.reject(Error('rejected'));
    assert.equal(send(4, undefined, 11), 1);
    await tick();
    assert.deepEqual(calls.shift(), [0, 11, 1, 0]);
});

test('click delivery is one-shot, restores focus and preserves duplicate pairs and original bytes', () => {
    const { notifications, calls, post, send } = browser();
    const info = [['duplicate', 'e\u0301'], ['duplicate', 'é'], ['\u0000', '🦊']];
    const id = 'hi\u0000🦊';
    assert.equal(post(id, undefined, { info, silent: true, requireInteraction: true }), 1);
    const notice = notifications[0];
    assert.deepEqual(notice.options, { tag: id, silent: true, requireInteraction: true });
    const click = notice.onclick;
    click(); click();
    assert.equal(send(1), 1);
    assert.equal(notice.closes, 1);
    assert.equal(notice.onclick, null);
    assert.deepEqual(calls, [[2, 0, { id, info }]]);
});

test('media blobs are revoked on constructor failure, replacement, dismissal or timer expiry', async () => {
    const { page, post, blobs, notifications, timers, revoked, calls } = browser();
    const send = id => post(id, 'g', {
        iconType: 'image/png', imageType: 'image/gif', expiresAfter: 45, body: 'details'
    }, [2, 1], [3, 4, 5]);
    assert.equal(send('one'), 1);
    assert.deepEqual(notifications[0].options, { body:'details', tag:'g', silent:false,
        requireInteraction:false, icon:'blob:1', image:'blob:2' });
    assert.equal(blobs[0].type, 'image/png');
    assert.deepEqual([...new Uint8Array(await blobs[1].arrayBuffer())], [3, 4, 5]);
    const stale = [...timers.keys()][0], staleClick = notifications[0].onclick;
    assert.equal(send('two'), 1);
    assert.deepEqual(revoked, ['blob:1', 'blob:2']);
    assert.equal(notifications[0].closes, 0);
    stale(); staleClick();
    assert.equal(calls.length, 0);
    assert.equal(timers.size, 1);
    assert.equal([...timers.values()][0], 45);
    [...timers.keys()][0]();
    assert.equal(notifications[1].closes, 1);
    assert.equal(timers.size, 0);
    send('closed');
    notifications[2].onclose();
    send('error');
    notifications[3].onerror();
    page.Notification = class { static permission = 'granted'; constructor() { throw Error('blocked'); } };
    assert.equal(send('invalid'), 0);
    assert.deepEqual(revoked, blobs.map((_, index) => 'blob:' + (index + 1)));
});

test('replacement can match two handles by id and tag, empty ids do not collide', async () => {
    const { post, send, calls, notifications } = browser();
    post('one', 'a'); post('two', 'b'); post('one', 'b');
    post(''); post('');
    send(8, undefined, 107);
    await tick();
    const [, token, list] = calls.shift();
    assert.equal(token, 107);
    assert.deepEqual(list.map(n => n.id), ['one', '', '']);
    assert.equal(notifications[0].onclose, null);
    assert.equal(notifications[1].onclose, null);
    assert.equal(notifications[3].options.tag, undefined);
    send(6, ['']);
    assert.deepEqual(notifications.map(n => n.closes), [0, 0, 0, 1, 1]);
    send(7, 'b');
    assert.equal(notifications[2].closes, 1);
});

test('FIFO capacity evicts only oldest handles, disposal closes what remains', () => {
    const { post, notifications, dispose } = browser();
    for (let i = 0; i < 258; i++) post(String(i));
    assert.deepEqual(notifications.slice(0, 3).map(n => n.closes), [1, 1, 0]);
    dispose(); dispose();
    assert.equal(notifications.every(n => n.closes === 1), true);
});

test('service worker enumeration merges with local snapshots and removes by explicit group', async () => {
    const { page, post, send, calls } = browser();
    let closed = 0;
    const filters = [];
    page.navigator = { serviceWorker: { getRegistration: async () => ({
        getNotifications: async function(filter) {
            filters.push(filter);
            return filter ? [{ close() { closed++; } }] : [
                { tag: 'g', title: 'duplicate' }, { tag: 'one' }, { tag: 'new', title: 'worker' },
                { tag: 'new' }, { tag: '' }, { title: 'anonymous' }
            ];
        }
    }) } };
    post('one', 'g');
    send(8, undefined, 77);
    send(7, 'g');
    await tick();
    assert.deepEqual(calls, [[1, 77, [
        { id:'one', group:'g', title:'one title' }, { id:'new', group:'new', title:'worker' },
        { id:'', group:null, title:'' }, { id:'', group:null, title:'anonymous' }
    ]]]);
    assert.deepEqual(filters, [undefined, { tag:'g' }]);
    assert.equal(closed, 1);
});

test('unmount settles outstanding permission and worker promises once, ignores stale responses', async () => {
    const { page, post, send, calls, dispose } = browser();
    post('before');
    page.Notification.permission = 'default';
    let grant, answer;
    page.Notification.requestPermission = () => new Promise(resolve => grant = resolve);
    page.navigator = { serviceWorker: { getRegistration: () => new Promise(resolve => answer = resolve) } };
    send(4, undefined, 1);
    send(8, undefined, 2);
    dispose();
    grant('granted'); answer(null);
    await tick();
    assert.deepEqual(calls, [[0, 1, 3, 0], [1, 2, [{ id:'before', title:'before title' }]]]);
});
