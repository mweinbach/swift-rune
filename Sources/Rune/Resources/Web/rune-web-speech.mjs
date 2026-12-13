import { wakeRuneBrowser } from './rune-web-wake.mjs';

// SpeechSynthesis is page-wide, but listeners, live utterances and WASM callbacks
// belong to one queue in one reactor. Older reactors import none of these names.
const reactors = new WeakMap();
const fallbackListeners = new WeakMap();

function listen(synth, changed) {
    if (typeof synth.addEventListener === 'function') {
        synth.addEventListener('voiceschanged', changed);
        return () => synth.removeEventListener?.('voiceschanged', changed);
    }
    let group = fallbackListeners.get(synth);
    if (!group) {
        const previous = synth.onvoiceschanged, handlers = new Set();
        const listener = event => {
            previous?.call(synth, event);
            for (const callback of [...handlers]) callback();
        };
        synth.onvoiceschanged = listener;
        group = { previous, handlers, listener };
        fallbackListeners.set(synth, group);
    }
    group.handlers.add(changed);
    return () => {
        group.handlers.delete(changed);
        if (group.handlers.size) return;
        if (synth.onvoiceschanged === group.listener) synth.onvoiceschanged = group.previous;
        fallbackListeners.delete(synth);
    };
}

function voices(synth) {
    try { return Array.from(synth.getVoices()); } catch { return []; }
}

function detach(utterance) {
    if (!utterance) return;
    for (const name of ['start', 'boundary', 'pause', 'resume', 'end', 'error']) utterance['on' + name] = null;
}

function stop(owner) {
    if (!owner.active) return;
    const utterance = owner.active;
    owner.active = null;
    detach(utterance);
    try { owner.synth.cancel(); } catch {}
}

function release(owner) {
    try { owner.unlisten?.(); } catch {}
    stop(owner);
}

function offset(value) {
    return Number.isFinite(value) ? Math.max(0, Math.min(0x7fffffff, Math.trunc(value))) : 0;
}

export function createRuneSpeechImports(getExports, doc = globalThis.document) {
    const owners = new Map();
    let response = null;
    const save = value => {
        response = new TextEncoder().encode(value);
        return response.length;
    };
    function command(code, key, low, high, pointer, count) {
        const wasm = getExports(), memory = wasm?.memory;
        if (!memory || typeof wasm.rune_web_speech_event !== 'function') return 0;
        const host = doc?.defaultView ?? globalThis;
        const send = (kind, start = 0, length = 0) => {
            wasm.rune_web_speech_event(key, kind, low, high, start, length);
            wakeRuneBrowser(memory);
        };
        if (code === 0) {
            let synth;
            try { synth = host.speechSynthesis; } catch { return 0; }
            if (!synth) return 0;
            const owner = { synth, active: null };
            reactors.set(memory, owners);
            owners.set(key, owner);
            try {
                owner.unlisten = listen(synth, () => {
                    if (owners.get(key) === owner) send(0);
                });
            } catch {}
            return 1;
        }
        const owner = owners.get(key);
        if (!owner) return 0;
        const {synth} = owner;
        switch (code) {
            case 1:
                return save(JSON.stringify(voices(synth).map(v => ({
                    id: v.voiceURI || v.name || '', name: v.name || '', language: v.lang || '',
                    isDefault: Boolean(v.default), localService: Boolean(v.localService)
                })).filter(v => v.id || v.name)));
            case 2: {
                let utterance;
                try {
                    if (typeof host.SpeechSynthesisUtterance !== 'function') return 0;
                    const input = new Uint8Array(memory.buffer, pointer >>> 0, count >>> 0);
                    const data = JSON.parse(new TextDecoder().decode(input));
                    utterance = new host.SpeechSynthesisUtterance(data.text);
                    utterance.rate = data.rate;
                    utterance.pitch = data.pitch;
                    utterance.volume = data.volume;
                    if (data.language) utterance.lang = data.language;
                    if (data.voice) {
                        const voice = voices(synth).find(v => v.voiceURI === data.voice || v.name === data.voice);
                        if (voice) utterance.voice = voice;
                    }
                } catch { return -1; }
                const emit = (kind, start = 0, length = 0) => {
                    if (owner.active !== utterance) return;
                    // A terminal callback may start the next utterance synchronously.
                    if (kind >= 6) {
                        owner.active = null;
                        detach(utterance);
                    }
                    send(kind, start, length);
                };
                utterance.onstart = () => emit(1);
                utterance.onpause = () => emit(4);
                utterance.onresume = () => emit(5);
                utterance.onend = () => emit(6);
                utterance.onerror = event => {
                    if (owner.active !== utterance) return;
                    const code = event.error ?? 'unknown';
                    if (code === 'canceled' || code === 'interrupted') emit(7);
                    else emit(8, 0, save(code));
                };
                utterance.onboundary = event => {
                    const start = offset(event.charIndex), length = offset(event.charLength);
                    if (event.name !== 'sentence') emit(2, start, length);
                    else if (length > 0) emit(3, start, length);
                };
                detach(owner.active);
                owner.active = utterance;
                try { synth.speak(utterance); } catch {
                    if (owner.active === utterance) owner.active = null;
                    detach(utterance);
                    return -2;
                }
                break;
            }
            case 3: try { synth.pause(); } catch { return -2; } break;
            case 4: try { synth.resume(); } catch { return -2; } break;
            case 5: stop(owner); break;
            case 6:
                owners.delete(key);
                release(owner);
                if (owners.size === 0) reactors.delete(memory);
                break;
            default: return 0;
        }
        return 1;
    }
    return {
        command,
        read(pointer, count) {
            const data = response;
            response = null;
            if (!data || data.length !== count) return 0;
            new Uint8Array(getExports().memory.buffer, pointer >>> 0, count).set(data);
            return 1;
        }
    };
}

export function disposeRuneSpeech(memory) {
    const owners = reactors.get(memory);
    if (!owners) return;
    reactors.delete(memory);
    const previous = [...owners.values()];
    owners.clear();
    for (const owner of previous) release(owner);
}
