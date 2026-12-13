function describe(error) {
    if (typeof error?.message === 'string') return error.message;
    if (typeof error?.name === 'string') return error.name;
    return String(error);
}

// Invoke navigator.share now, while the initiating click or key still has
// transient activation. Even a synchronous refusal is delivered on a later
// microtask, after Swift releases its shared JSON buffer.
export function presentWebShare({id, title, text, url, files}, navigator, reply) {
    const send = result => reply({kind: 'shareReply', id, ...result});
    const refuse = why => queueMicrotask(() => send({unsupported: why}));
    if (files?.length) {
        refuse("the web can't share a file by its path");
        return;
    }
    let promise;
    try {
        const share = navigator?.share;
        if (typeof share !== 'function') {
            refuse('this browser has no navigator.share');
            return;
        }
        const data = {};
        for (const [key, value] of Object.entries({title, text, url})) {
            if (typeof value === 'string') data[key] = value;
        }
        promise = share.call(navigator, data);
    } catch (error) {
        const message = describe(error);
        queueMicrotask(() => send({error: message}));
        return;
    }
    Promise.resolve(promise).then(
        () => send({service: 'navigator.share'}),
        error => send(error?.name === 'AbortError' ? {cancel: true} : {error: describe(error)})
    );
}
