// One listener set per browsing context. Each canvas owns its own dirty flag,
// including canvases that run independent Swift reactors on the same page.
const pages = new WeakMap();

function read(get, fallback) {
    try { return get() ?? fallback; }
    catch { return fallback; }
}

export function currentUrl(win = window) {
    const href = read(() => win.location.href, '');
    return typeof href === 'string' ? href : '';
}

function network(win) {
    const nav = read(() => win.navigator, null);
    const link = read(() => nav.connection, null);
    const online = read(() => nav.onLine, true);
    const connection = read(() => link.type, null);
    return {kind: 'network', online: typeof online === 'boolean' ? online : true,
        connection: typeof connection === 'string' ? connection : null,
        saveData: read(() => link.saveData, false) === true};
}

function updateHistory(win, url, replace, deferSync = false) {
    const before = currentUrl(win);
    const target = new URL(url, before || win.document.baseURI);
    if (target.protocol !== 'http:' && target.protocol !== 'https:') throw new Error('Unsupported history scheme');
    if (target.origin !== win.location.origin) throw new Error('Cross-origin history update');
    if (replace) win.history.replaceState(null, '', target.href);
    else win.history.pushState(null, '', target.href);
    const after = currentUrl(win);
    const href = after && before !== after ? after : target.href;
    // An imported function runs inside a Swift transaction. Reentering the reactor
    // here would alias inout state. Coalesce rapid writes to the final location.
    if (deferSync) queueMicrotask(() => pages.get(win)?.location(currentUrl(win), false));
    else pages.get(win)?.location(href, false);
    return href;
}

// op 0 queries the required UTF-8 size or reads the current href. Ops 1 and 2
// perform the synchronous write and defer sibling notification until Swift returns.
export function historyImport(win, buffer, op, ptr, length, out, capacity) {
    try {
        if (!op) {
            const encoded = new TextEncoder().encode(currentUrl(win));
            if (capacity >= encoded.length) new Uint8Array(buffer, out >>> 0, encoded.length).set(encoded);
            return encoded.length;
        }
        if (op !== 1 && op !== 2) return 0;
        const url = new TextDecoder('utf-8', {fatal:true}).decode(new Uint8Array(buffer, ptr >>> 0, length >>> 0));
        updateHistory(win, url, op === 2, true);
        return 1;
    } catch { return 0; }
}

export function pushUrl(url, win = window) { return updateHistory(win, url, false); }
export function replaceUrl(url, win = window) { return updateHistory(win, url, true); }

function createPage(win) {
    const clients = new Set();
    const listeners = [];
    let href = currentUrl(win);
    let guarded = false;
    let dispatching = false;
    const pending = [];

    function listen(target, type, fn) {
        if (!target) return;
        try {
            target.addEventListener(type, fn);
            listeners.push(() => target.removeEventListener(type, fn));
        } catch {} // NetworkInformation and sandboxed frames may restrict access.
    }
    function prompt(event) {
        event.preventDefault();
        try { event.returnValue = ''; } catch {}
    }
    function updateGuard() {
        const enabled = Array.from(clients).some(client => client.confirmLeave);
        if (guarded === enabled) return;
        if (enabled) win.addEventListener('beforeunload', prompt);
        else win.removeEventListener('beforeunload', prompt);
        guarded = enabled;
    }

    // Deliver navigation to every island before any hook can replace the URL.
    // An effect triggered by a hook queues a later, silent synchronization.
    function publish(event) {
        pending.push(event);
        if (dispatching) return;
        dispatching = true;
        try {
            while (pending.length) {
                const next = pending.shift();
                for (const client of clients) client.emit(next);
                if (next.kind !== 'browserURL' || next.navigation) {
                    for (const client of clients) client.sync();
                }
            }
        } finally { dispatching = false; }
    }
    function location(next, navigation) {
        if (!next || href === next) return;
        href = next;
        publish({kind:'browserURL', text:href, navigation});
    }
    const navigate = () => location(currentUrl(win), true);
    const refresh = () => publish(network(win));
    listen(win, 'popstate', navigate);
    listen(win, 'hashchange', navigate);
    listen(win, 'pagehide', () => publish({kind:'pagehide'}));
    listen(win, 'pageshow', event => {
        publish({kind:'pageshow', persisted:event.persisted === true});
        if (event.persisted) { navigate(); refresh(); }
    });
    listen(win, 'online', refresh);
    listen(win, 'offline', refresh);
    listen(read(() => win.navigator.connection, null), 'change', refresh);

    return {
        location, updateGuard,
        add(client) {
            clients.add(client);
            const active = currentUrl(win);
            if (active && active !== href) location(active, false);
            else if (href) client.emit({kind:'browserURL', text:href, navigation:false});
            client.emit(network(win));
            client.sync();
        },
        remove(client) {
            clients.delete(client);
            updateGuard();
            if (clients.size) return;
            for (const remove of listeners) { try { remove(); } catch {} }
            pages.delete(win);
        }
    };
}

export function mountRuneNavigation(win, emit, takeEffects) {
    const page = pages.get(win) ?? createPage(win);
    pages.set(win, page);
    let disposed = false;
    const client = {
        confirmLeave: false,
        emit,
        sync() {
            if (disposed) return;
            const effects = takeEffects();
            if (!effects) return;
            client.confirmLeave = effects.confirmLeave === true;
            page.updateGuard();
            for (const {url, action} of effects.history ?? []) {
                if (action !== 'push' && action !== 'replace') continue;
                try { updateHistory(win, url, action === 'replace'); }
                catch { /* Do not expose sensitive URLs or publish a failed navigation. */ }
            }
        },
        syncLocation() { if (!disposed) page.location(currentUrl(win), false); },
        dispose() {
            if (disposed) return;
            disposed = true;
            page.remove(client);
        }
    };
    try { page.add(client); }
    catch (error) { client.dispose(); throw error; }
    return client;
}
