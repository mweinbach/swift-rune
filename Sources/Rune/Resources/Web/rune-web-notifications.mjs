import { wakeRuneBrowser } from './rune-web-wake.mjs';

const reactors = new WeakMap();
const decode = new TextDecoder('utf-8', { ignoreBOM: true });
const encode = new TextEncoder();

function attempt(op, fallback) {
    try { return op(); } catch { return fallback; }
}

function availability(page) {
    return attempt(() => page?.isSecureContext === true && typeof page.Notification === 'function'
        ? page.Notification : null, null);
}

function authorization(value) {
    switch (value) {
        case 'granted': return 1;
        case 'denied': return 2;
        case 'default': return 3;
        default: return 0;
    }
}

async function serviceNotifications(page, filter) {
    try {
        const registration = await page?.navigator?.serviceWorker?.getRegistration?.();
        const notices = filter === undefined ? await registration?.getNotifications?.()
            : await registration?.getNotifications?.(filter);
        if (Array.isArray(notices)) return notices;
    } catch {}
    return [];
}

// Page notifications are local to the reactor. The browser is responsible for
// replacing an existing non-empty tag, including one supplied by a worker.
function createReactor(page, memory, notify) {
    const notices = new Set(), requests = new Set();
    let disposed = false;
    const permission = () => attempt(() => authorization(availability(page)?.permission), 0);
    const focus = () => attempt(() => page.focus());

    function retire(record, close) {
        if (!notices.delete(record)) return;
        const { entry, timer, urls } = record;
        if (timer != null) attempt(() => page.clearTimeout(timer));
        for (const name of ['onclick', 'onclose', 'onerror']) attempt(() => { entry[name] = null; });
        if (close) attempt(() => entry.close());
        for (const url of urls) attempt(() => page.URL.revokeObjectURL(url));
    }

    function schedule(record, remaining) {
        // Web timers use a signed delay, even though the API accepts UInt32.
        const delay = Math.min(remaining, 0x7fffffff);
        record.timer = attempt(() => page.setTimeout(() => {
            if (!notices.has(record)) return;
            if (delay < remaining) schedule(record, remaining - delay);
            else retire(record, true);
        }, delay));
    }

    function post(message, icon, iconLength, image, imageLength) {
        const Notice = availability(page);
        if (!Notice || permission() !== 1) return 0;
        const { id, group, title, tag, body, info, silent, requireInteraction, expiresAfter } = message;
        const options = { silent, requireInteraction };
        if (body) options.body = body;
        if (tag) options.tag = tag;
        const urls = [];
        const attach = (key, type, start, size) => {
            if (!size || !type) return;
            const bytes = new Uint8Array(memory.buffer, start >>> 0, size >>> 0);
            const url = attempt(() => page.URL.createObjectURL(new page.Blob([bytes], { type })));
            if (url) { options[key] = url; urls.push(url); }
        };
        const entry = attempt(() => {
            attach('icon', message.iconType, icon, iconLength);
            attach('image', message.imageType, image, imageLength);
            return new Notice(title, options);
        });
        if (!entry) {
            for (const url of urls) attempt(() => page.URL.revokeObjectURL(url));
            return 0;
        }
        const record = { id, group, title, tag, entry, urls };
        for (const previous of notices) {
            if ((id && previous.id === id) || (tag && previous.tag === tag)) {
                // The browser may already have replaced the platform object.
                // Closing the old JS handle can dismiss its replacement.
                retire(previous, false);
            }
        }
        notices.add(record);
        if (notices.size > 256) retire(notices.values().next().value, true);
        attempt(() => {
            entry.onclick = () => {
                if (!notices.has(record)) return;
                retire(record, true);
                focus();
                notify(2, 0, 0, { id, info });
            };
            entry.onclose = entry.onerror = () => retire(record, false);
        });
        if (expiresAfter) schedule(record, expiresAfter);
        return 1;
    }

    // Pending permission and service-worker promises do not own callbacks
    // after a reactor is unmounted. Always resolve a Swift waiter once.
    function wait(operation, complete, fallback) {
        const settle = result => {
            if (requests.delete(cancel)) complete(result);
        };
        const cancel = () => settle(fallback);
        requests.add(cancel);
        Promise.resolve(operation).then(settle, cancel);
        return 1;
    }

    function requestPermission(token) {
        const Notice = availability(page);
        if (!Notice) return 0;
        const before = permission();
        const request = attempt(() => Notice.requestPermission());
        const result = request?.then ? Promise.resolve(request).then(authorization, permission) : permission();
        return wait(result, after => notify(0, token, after, after !== before), before);
    }

    function delivered(token) {
        const output = Array.from(notices, ({ id, group, title }) => ({ id, group, title }));
        return wait(serviceNotifications(page), list => {
            const seen = new Set(output.flatMap(item => [item.id, item.group]).filter(Boolean));
            for (const item of list) {
                const id = attempt(() => typeof item.tag === 'string' ? item.tag : '', '');
                if (id && seen.has(id)) continue;
                const title = attempt(() => typeof item.title === 'string' ? item.title : '', '');
                output.push({ id, group: id || null, title });
                if (id) seen.add(id);
            }
            notify(1, token, 0, output);
        }, []);
    }

    return {
        // Op is shared with BrowserNotifications.swift.
        run(op, token, ptr, length, icon, iconLength, image, imageLength) {
            if (disposed) return 0;
            const read = () => JSON.parse(decode.decode(new Uint8Array(memory.buffer, ptr >>> 0, length >>> 0)));
            switch (op) {
                case 0: return availability(page) ? 1 : 0;
                case 1: return page?.document?.visibilityState === 'visible'
                    && page.document.hasFocus?.() === true ? 1 : 0;
                case 2: focus(); return 1;
                case 3: return permission();
                case 4: return requestPermission(token);
                case 5: return post(read(), icon, iconLength, image, imageLength);
                case 6: {
                    const ids = new Set(read());
                    for (const record of notices) if (ids.has(record.id)) retire(record, true);
                    return 1;
                }
                case 7: {
                    const group = read();
                    if (!group) return 0;
                    for (const record of notices) if (record.group === group) retire(record, true);
                    serviceNotifications(page, { tag: group }).then(list => {
                        for (const entry of list) attempt(() => entry.close());
                    });
                    return 1;
                }
                case 8: return delivered(token);
                default: return 0;
            }
        },
        dispose() {
            disposed = true;
            for (const record of notices) retire(record, true);
            for (const cancel of requests) cancel();
        }
    };
}

export function createRuneNotificationImports(getMemory, doc, event) {
    let response;
    function notify(kind, token, value, data) {
        const previous = response;
        try {
            response = kind === 0 ? null : encode.encode(JSON.stringify(data));
            event(kind, token, value, response?.length ?? Number(data));
        } finally {
            response = previous;
        }
        wakeRuneBrowser(getMemory());
    }
    return {
        notifications(...args) {
            const memory = getMemory();
            let state = reactors.get(memory);
            if (!state) {
                state = createReactor(doc?.defaultView ?? globalThis.window, memory, notify);
                reactors.set(memory, state);
            }
            return attempt(() => state.run(...args), 0);
        },
        notificationsRead(ptr, size) {
            if (!response || size !== response.length) return 0;
            new Uint8Array(getMemory().buffer, ptr >>> 0, size).set(response);
            response = null;
            return 1;
        }
    };
}

export function disposeRuneNotifications(memory) {
    reactors.get(memory)?.dispose();
    reactors.delete(memory);
}
