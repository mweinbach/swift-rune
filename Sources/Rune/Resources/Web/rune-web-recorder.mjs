// Each reactor owns its prompts, MediaRecorder instances, analyser timers and object URLs.
// Commands are drained in the input turn so capture can begin with transient user activation.
export function recordingPermission(state) {
    switch (state?.trim()) {
        case 'granted': return 'granted';
        case 'denied': return 'denied';
        default: return 'undetermined';
    }
}

export function recordingError(error) {
    let message;
    switch (error?.name?.trim()) {
        case 'NotAllowedError':
        case 'PermissionDeniedError': message = 'microphone access is denied'; break;
        case 'NotFoundError':
        case 'DevicesNotFoundError':
        case 'OverconstrainedError': message = 'no microphone is connected'; break;
        case 'NotReadableError':
        case 'TrackStartError': message = 'the microphone is in use by another app'; break;
        case 'SecurityError': message = 'microphone recording requires a secure context (HTTPS)'; break;
        case 'AbortError': message = 'microphone startup was interrupted'; break;
        default: message = "couldn't open the microphone"; break;
    }
    const detail = error?.message?.trim();
    return detail ? message + ': ' + detail : message;
}

export function recordingMeter(samples) {
    let peak = 0, sum = 0;
    for (const value of samples) {
        const v = Number.isFinite(value) ? value : 0;
        peak = Math.max(peak, Math.abs(v));
        sum += v * v;
    }
    return {peak, meanSquare: samples.length ? sum / samples.length : 0};
}

export function createRuneRecorderHost(wasm, {doc, wake}) {
    if (!wasm.rune_web_recorder_next || !wasm.rune_web_recorder_event) return null;
    const view = doc?.defaultView ?? globalThis;
    const nav = view.navigator;
    const Ctor = view.MediaRecorder;
    const encoder = new TextEncoder(), decoder = new TextDecoder();
    const sessions = new Map(), urls = new Set();
    let draining = false, disposed = false, version = 0, cached = 'undetermined';
    const now = () => view.performance.now();
    const live = r => !disposed && sessions.get(r.id) === r;

    function send(id, kind, fields = {}) {
        if (disposed) return false;
        const bytes = encoder.encode(JSON.stringify({id, kind, ...fields}));
        const address = wasm.rune_web_buffer(bytes.length);
        new Uint8Array(wasm.memory.buffer, address, bytes.length).set(bytes);
        const accepted = Boolean(wasm.rune_web_recorder_event(bytes.length));
        if (kind !== 'availability') {
            if (accepted && id && kind !== 'level') wake();
            if (!draining) drain();
        }
        return accepted;
    }

    const unavailable = view.isSecureContext === false
        ? 'microphone recording requires a secure context (HTTPS)'
        : typeof nav?.mediaDevices?.getUserMedia !== 'function'
            ? 'the browser does not provide microphone capture'
            : typeof Ctor !== 'function' ? 'the browser does not provide MediaRecorder' : undefined;
    send(0, 'availability', {message: unavailable});

    async function query() {
        const stamp = version;
        try {
            const result = await nav.permissions.query({name: 'microphone'});
            if (stamp === version) cached = recordingPermission(result.state);
        } catch { /* Permissions API support is optional. */ }
        send(0, 'permission', {permission: cached});
    }

    function stopTracks(stream) {
        for (const track of stream?.getTracks() ?? []) {
            try { track.stop(); } catch {}
        }
    }

    async function request(id) {
        let permission = 'granted';
        try {
            const stream = await nav.mediaDevices.getUserMedia({audio: true});
            stopTracks(stream);
        } catch (error) {
            permission = error?.name === 'SecurityError' ? 'restricted' : 'denied';
        }
        version++;
        cached = permission;
        send(id, 'permission', {permission});
    }

    function stopMeter(r) {
        if (r.meter != null) view.clearInterval(r.meter);
        r.meter = null;
        try { r.source?.disconnect(); } catch {}
        try { r.context?.close()?.catch?.(() => {}); } catch {}
        r.source = r.context = null;
    }

    function startMeter(r) {
        const AudioContext = view.AudioContext ?? view.webkitAudioContext;
        if (!AudioContext) return;
        try {
            const context = r.context = new AudioContext();
            const analyser = context.createAnalyser();
            analyser.fftSize = 1024;
            r.source = context.createMediaStreamSource(r.stream);
            r.source.connect(analyser);
            if (typeof analyser.getFloatTimeDomainData !== 'function') { stopMeter(r); return; }
            const samples = new Float32Array(analyser.fftSize);
            context.resume()?.catch?.(() => {});
            r.meter = view.setInterval(() => {
                if (!live(r) || r.since == null || r.stopping) return;
                try { analyser.getFloatTimeDomainData(samples); }
                catch { stopMeter(r); return; }
                send(r.id, 'level', recordingMeter(samples));
            }, 33);
        } catch { stopMeter(r); }
    }

    function pauseClock(r) {
        if (r.since == null) return;
        r.elapsed += Math.max(0, now() - r.since);
        r.since = null;
    }

    function detach(r) {
        stopMeter(r);
        for (const track of r.tracks ?? []) track.onended = null;
        r.tracks = [];
    }

    function discard(r) {
        sessions.delete(r.id);
        detach(r);
        if (r.timeout != null) view.clearTimeout(r.timeout);
        if (r.recorder) {
            r.recorder.ondataavailable = r.recorder.onstop = r.recorder.onerror = null;
            if (r.recorder.state !== 'inactive') {
                try { r.recorder.stop(); } catch {}
            }
        }
        stopTracks(r.stream);
        r.chunks = [];
    }

    function revoke(url) {
        if (urls.delete(url)) view.URL.revokeObjectURL(url);
    }

    // The last dataavailable is delivered after stop() returns. Keep the recorder and all
    // preceding chunks alive until onstop, with a bounded fallback for broken browsers.
    function complete(r, timedOut = false) {
        if (!live(r)) return;
        pauseClock(r);
        const duration = r.elapsed / 1000;
        let url, message;
        if (timedOut && !r.chunks.length) message = "the recorder didn't stop";
        else {
            try {
                const blob = new view.Blob(r.chunks, {type: r.mime});
                url = view.URL.createObjectURL(blob);
                urls.add(url);
            } catch { message = "couldn't assemble recorded audio Blob"; }
        }
        discard(r);
        const kind = r.interrupted ? 'interrupted' : url ? 'stopped' : 'failed';
        if (!send(r.id, kind, {duration, url, message: r.interrupted || message})) revoke(url);
    }

    function stop(r, interruption) {
        r.interrupted = interruption;
        if (r.stopping) return;
        r.stopping = true;
        pauseClock(r);
        detach(r);
        if (r.recorder?.state === 'inactive') { complete(r); return; }
        r.timeout = view.setTimeout(() => complete(r, true), 2000);
        try { r.recorder.stop(); } catch { complete(r); }
    }

    async function start(command) {
        const {id, candidates, device} = command;
        const r = {id, chunks: [], since: null, elapsed: 0};
        sessions.set(id, r);
        try {
            r.stream = await nav.mediaDevices.getUserMedia({audio: device ? {deviceId: {exact: device}} : true});
        } catch (error) {
            if (!live(r)) return;
            discard(r);
            let permission;
            if (error?.name === 'NotAllowedError' || error?.name === 'PermissionDeniedError') permission = 'denied';
            if (error?.name === 'SecurityError') permission = 'restricted';
            if (permission) { version++; cached = permission; }
            send(id, 'failed', {permission, message: recordingError(error)});
            return;
        }
        if (!live(r)) { stopTracks(r.stream); return; }
        version++;
        cached = 'granted';
        try {
            const mimeType = candidates.find(mime => {
                try { return Ctor.isTypeSupported?.(mime); } catch { return false; }
            });
            const recorder = r.recorder = mimeType
                ? new Ctor(r.stream, {mimeType}) : new Ctor(r.stream);
            r.mime = recorder.mimeType || mimeType || candidates[0];
            recorder.ondataavailable = ({data}) => {
                if (live(r) && data?.size > 0) r.chunks.push(data);
            };
            recorder.onstop = () => {
                if (!r.stopping) r.interrupted = 'microphone recording ended unexpectedly';
                complete(r);
            };
            recorder.onerror = event => {
                if (!live(r)) return;
                const reason = event.error?.message || 'the microphone stopped recording';
                if (!r.stopping) r.interrupted = reason;
                complete(r);
            };
            r.tracks = r.stream.getAudioTracks();
            for (const track of r.tracks) {
                track.onended = () => { if (live(r)) stop(r, 'the microphone went away'); };
            }
            recorder.start(100);
            r.since = now();
            startMeter(r);
        } catch (error) {
            discard(r);
            const message = r.recorder ? "couldn't start MediaRecorder" : "couldn't create MediaRecorder";
            send(id, 'failed', {message: error?.message ? message + ': ' + error.message : message});
            return;
        }
        if (!send(id, 'began')) discard(r);
    }

    function apply(command) {
        const {id, kind} = command;
        if (kind === 'query') { void query(); return; }
        if (kind === 'request') { void request(id); return; }
        if (kind === 'start') { void start(command); return; }
        if (kind === 'revoke') { revoke(command.url); return; }
        const r = sessions.get(id);
        if (!r) return;
        if (kind === 'cancel') { discard(r); return; }
        if (!r.recorder) return;
        if (kind === 'stop') { stop(r); return; }
        if (r.stopping) return;
        try {
            if (kind === 'pause' && r.recorder.state === 'recording') {
                r.recorder.pause();
                pauseClock(r);
            } else if (kind === 'resume' && r.recorder.state === 'paused') {
                r.recorder.resume();
                r.since = now();
            }
        } catch { stop(r, "couldn't change microphone recording state"); }
    }

    function drain() {
        if (draining || disposed) return;
        draining = true;
        try {
            let size;
            while ((size = wasm.rune_web_recorder_next()) > 0) {
                const address = wasm.rune_web_buffer(0);
                const bytes = new Uint8Array(wasm.memory.buffer, address, size);
                for (const command of JSON.parse(decoder.decode(bytes))) apply(command);
            }
        } finally { draining = false; }
    }

    return {
        drain,
        dispose() {
            if (disposed) return;
            disposed = true;
            for (const r of sessions.values()) discard(r);
            for (const url of urls) revoke(url);
            wasm.rune_web_recorder_event(0);
        },
    };
}
