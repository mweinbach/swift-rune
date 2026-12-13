// Resolve links against the owning document. A same-tab SPA router never sees
// cross-origin destinations or mail addresses.
function checkedURL(value, base) {
    const target = new URL(value, base);
    if (!['http:', 'https:', 'mailto:'].includes(target.protocol)) throw new Error('Unsupported link scheme.');
    return target;
}

export function openLink(url, win = window) {
    const target = checkedURL(url);
    const activation = win.navigator.userActivation;
    // Read before opening. A browser isolating the new tab returns null for
    // both a successful open and a blocked one.
    const active = !activation || activation.isActive;
    win.open(target.href, '_blank', 'noopener,noreferrer');
    return active;
}

export function resolveLink(url, doc = document) {
    const target = checkedURL(url, doc.baseURI);
    return [target.href, target.protocol !== 'mailto:' && target.origin === doc.location.origin];
}

export function assignLink(href, win = window) {
    win.location.assign(checkedURL(href).href);
}

export function drainExternalLinks(wasm, doc, encoder, decoder, navigation) {
    if (typeof wasm.rune_web_links !== 'function') return false;
    const bytes = wasm.rune_web_links();
    if (!(bytes > 0)) return false;
    // Snapshot before the first route callback can grow memory or reuse scratch.
    const ptr = wasm.rune_web_buffer(0);
    const links = JSON.parse(decoder.decode(new Uint8Array(wasm.memory.buffer, ptr, bytes)));
    const win = doc.defaultView ?? window;
    let answered = false;
    for (const {url, sameTab, id} of links) {
        let status = 0;
        try {
            if (sameTab) {
                const [href, local] = resolveLink(url, doc);
                let handled = false;
                if (local && typeof wasm.rune_web_link_route === 'function') {
                    const payload = encoder.encode(href);
                    const pointer = wasm.rune_web_buffer(payload.byteLength);
                    new Uint8Array(wasm.memory.buffer, pointer, payload.byteLength).set(payload);
                    handled = wasm.rune_web_link_route(payload.byteLength) !== 0;
                }
                if (!handled) assignLink(href, win);
                else navigation?.syncLocation();
            } else if (!openLink(url, win)) {
                status = 1;
            }
        } catch {
            status = 2;
        }
        // Treat URLs as sensitive. Never expose a browser exception containing
        // the original URL or an unredacted message to console output.
        if (id !== '0' && typeof wasm.rune_web_link_result === 'function') {
            wasm.rune_web_link_result(BigInt(id), status);
            answered = true;
        }
    }
    return answered;
}
