// A browser mount owns every element, callback, object URL and track in
// this registry. IDs are scoped to one reactor, including on shared pages.
export function createRuneVideoHost(wasm, {doc, wake}) {
    if (!wasm.rune_web_video_enable || !wasm.rune_web_video_next || !wasm.rune_web_video_event) return null;
    const view = doc.defaultView ?? globalThis;
    const prototype = view.HTMLVideoElement?.prototype;
    const rvfc = typeof prototype?.requestVideoFrameCallback === 'function';
    const pipRequest = typeof prototype?.requestPictureInPicture === 'function';
    const encoder = new TextEncoder(), decoder = new TextDecoder();
    const elements = new Map();
    let disposed = false, draining = false;
    wasm.rune_web_video_enable(1 | (rvfc ? 2 : 0) | (doc.pictureInPictureEnabled ? 4 : 0) | (pipRequest ? 8 : 0));

    function send(record, event) {
        if (disposed || elements.get(record.id) !== record) return;
        const bytes = encoder.encode(JSON.stringify({id: record.id, ...event}));
        const ptr = wasm.rune_web_buffer(bytes.length);
        new Uint8Array(wasm.memory.buffer, ptr, bytes.length).set(bytes);
        if (wasm.rune_web_video_event(bytes.length)) wake();
        if (!draining) drain();
    }

    function report(record, failure) {
        const {media} = record;
        if (media.readyState >= 1 || failure || media.error) {
            clearTimeout(record.loadTimer);
            record.loadTimer = null;
        }
        const flags = (media.seeking ? 1 : 0) | (media.ended ? 2 : 0) | (media.paused ? 4 : 0);
        const fields = [
            record.id, record.seq, media.readyState, media.duration, media.videoWidth ?? 0, media.videoHeight ?? 0,
            media.currentTime, flags, failure ? 4 : media.error?.code ?? 0,
            record.frameToken, record.frameTime, record.eventToken,
        ];
        send(record, {kind: 'state', fields, infiniteDuration: media.duration === Infinity,
            disabled: Boolean(media.disablePictureInPicture), message: failure ?? media.error?.message});
    }

    function streamURL(id, stream) {
        if (!Number.isSafeInteger(stream.length) || stream.length < 0) throw Error('Invalid media stream length');
        const parts = [];
        let position = 0;
        while (position < stream.length) {
            const wanted = Math.min(128 * 1024, stream.length - position);
            const count = wasm.rune_web_video_stream(id, position, wanted);
            if (count <= 0 || count > wanted) throw Error('Failed to read the media stream');
            const address = wasm.rune_web_buffer(0);
            parts.push(new Uint8Array(wasm.memory.buffer, address, count).slice());
            position += count;
        }
        return view.URL.createObjectURL(new view.Blob(parts, {type: stream.mime}));
    }

    function cancelFrame(r) {
        if (r.callback == null) return;
        r.media.cancelVideoFrameCallback?.(r.callback);
        r.callback = null;
    }

    function requestFrame(r) {
        if (r.callback != null || !r.video || !rvfc) return;
        r.callback = r.media.requestVideoFrameCallback((_, metadata) => {
            r.callback = null;
            r.frameToken++;
            r.frameTime = metadata.mediaTime;
            report(r);
        });
    }

    function modes(r) {
        for (const [id, item] of r.tracks) {
            if (!item.track) continue;
            const mode = id !== r.active ? 'disabled' : r.pip && r.nativeCaptions ? 'showing' : 'hidden';
            if (item.track.mode !== mode) item.track.mode = mode;
        }
    }

    function removeTrack(r, id) {
        const item = r.tracks.get(id);
        if (!item) return;
        r.tracks.delete(id);
        item.listeners.abort();
        if (item.track) item.track.mode = 'disabled';
        item.element.remove();
    }

    function syncTracks(r, batch) {
        const desired = new Map(batch.tracks.map(spec => [spec.id, spec.revision]));
        for (const [id, item] of r.tracks) {
            if (desired.get(id) !== item.revision) removeTrack(r, id);
        }
        if (r.active !== batch.activeTrack && r.tracks.has(r.active)) r.tracks.get(r.active).last = null;
        r.active = batch.activeTrack;
        r.nativeCaptions = batch.pipNativeCaptions;
        for (const spec of batch.tracks) {
            if (r.tracks.has(spec.id)) continue;
            const element = doc.createElement('track');
            element.kind = 'subtitles';
            if (spec.language) element.srclang = spec.language;
            if (spec.label) element.label = spec.label;
            element.src = spec.url;
            const listeners = new AbortController();
            const {signal} = listeners;
            const item = {element, track: element.track, revision: spec.revision, listeners};
            item.refresh = () => {
                if (r.active !== spec.id || r.tracks.get(spec.id) !== item) return;
                const cues = [];
                const list = item.track?.activeCues;
                const count = Math.min(4096, list?.length ?? 0);
                for (let i = 0; i < count; i++) {
                    const text = list[i]?.text;
                    if (typeof text === 'string' && text.length) cues.push(text);
                }
                if (item.last && item.last.length === cues.length && item.last.every((value, i) => value === cues[i])) return;
                item.last = cues;
                send(r, {kind: 'cues', trackID: spec.id, revision: spec.revision, cues});
            };
            r.tracks.set(spec.id, item);
            element.addEventListener('load', item.refresh, {signal});
            element.addEventListener('error', item.refresh, {signal});
            item.track?.addEventListener('cuechange', item.refresh, {signal});
            r.media.appendChild(element);
        }
        modes(r);
        r.tracks.get(r.active)?.refresh();
    }

    function inPiP(r, active) {
        if (r.pip === active) return;
        r.pip = active;
        modes(r);
        send(r, {kind: 'pip', active});
    }

    function requestPiP(r, active) {
        if (!r.video) return;
        try {
            if (active && !r.media.disablePictureInPicture && doc.pictureInPictureEnabled) {
                r.media.requestPictureInPicture?.()?.catch(() => {});
            } else if (!active && doc.pictureInPictureElement === r.media) {
                doc.exitPictureInPicture?.()?.catch(() => {});
            }
        } catch {}
    }

    function remove(id) {
        const r = elements.get(id);
        if (!r) return;
        elements.delete(id);
        r.listeners.abort();
        cancelFrame(r);
        clearTimeout(r.loadTimer);
        clearTimeout(r.heartbeat);
        requestPiP(r, false);
        for (const id of r.tracks.keys()) removeTrack(r, id);
        r.media.pause();
        r.media.removeAttribute('src');
        r.media.load();
        if (r.url) view.URL.revokeObjectURL(r.url);
    }

    function heartbeat(r) {
        if (r.heartbeat != null || (r.media.paused && !r.media.seeking)) return;
        r.heartbeat = setTimeout(() => {
            r.heartbeat = null;
            if (elements.get(r.id) !== r || (r.media.paused && !r.media.seeking)) return;
            report(r);
            heartbeat(r);
        }, 250);
    }

    function create(command, stream) {
        const {id, seq, kind} = command;
        remove(id);
        const video = kind === 'video', media = doc.createElement(video ? 'video' : 'audio');
        const listeners = new AbortController(), {signal} = listeners;
        const r = {id, seq, media, video, listeners, callback: null, frameToken: 0, frameTime: null,
            eventToken: 0, tracks: new Map(), pip: false, nativeCaptions: false};
        elements.set(id, r);
        media.crossOrigin = 'anonymous';
        media.preload = 'metadata';
        media.defaultMuted = media.muted = command.muted;
        media.volume = Math.max(0, Math.min(1, command.volume));
        if (video) {
            media.setAttribute('playsinline', '');
            media.addEventListener('enterpictureinpicture', () => inPiP(r, true), {signal});
            media.addEventListener('leavepictureinpicture', () => inPiP(r, false), {signal});
        }
        const events = ['loadedmetadata', 'durationchange', 'canplay', 'seeked', 'ended', 'error', 'playing', 'pause'];
        if (video) events.push('loadeddata', 'resize');
        for (const name of events) {
            media.addEventListener(name, () => {
                if (video && ['loadeddata', 'seeked', 'resize'].includes(name)) r.eventToken++;
                report(r);
                r.tracks.get(r.active)?.refresh();
                heartbeat(r);
            }, {signal});
        }
        try {
            if (stream) r.url = streamURL(id, stream);
            r.loadTimer = setTimeout(() => report(r), 30_001);
            media.src = r.url ?? command.url;
            media.load();
        } catch (e) { report(r, String(e.message ?? e)); }
    }

    function apply(command, stream) {
        if (command.op === 'create') { create(command, stream); return; }
        const r = elements.get(command.id);
        if (!r || command.seq <= r.seq) return;
        r.seq = command.seq;
        const {media} = r;
        const reject = e => send(r, {kind: 'playError', playID: command.playId,
            name: String(e?.name ?? ''), message: String(e?.message ?? '')});
        switch (command.op) {
            case 'remove': remove(command.id); break;
            case 'muted': media.muted = command.muted; break;
            case 'volume': media.volume = command.volume; break;
            case 'seek':
            case 'currentTime':
                if (command.fast && typeof media.fastSeek === 'function') {
                    try { media.fastSeek(command.at); } catch { media.currentTime = command.at; }
                } else media.currentTime = command.at;
                heartbeat(r);
                break;
            case 'rate':
                try { media.playbackRate = command.rate; }
                catch { media.playbackRate = Math.max(0.25, Math.min(4, command.rate)); }
                break;
            case 'play':
                try { media.play()?.catch(reject); } catch (error) { reject(error); }
                heartbeat(r);
                break;
            case 'pause': media.pause(); break;
            case 'requestFrame': requestFrame(r); break;
            case 'cancelFrame': cancelFrame(r); break;
        }
    }

    function drain() {
        if (disposed || draining) return;
        draining = true;
        try {
            while (true) {
                const count = wasm.rune_web_video_next();
                if (count === 0) return;
                if (count < 0) throw Error('Cannot serialize web media commands');
                const address = wasm.rune_web_buffer(0);
                const batches = JSON.parse(decoder.decode(new Uint8Array(wasm.memory.buffer, address, count)));
                for (const batch of batches) {
                    if (batch.dispose) { remove(batch.id); continue; }
                    for (const command of batch.commands) apply(command, batch.stream);
                    const r = elements.get(batch.id);
                    if (!r) continue;
                    if (batch.tracks) syncTracks(r, batch);
                    if (typeof batch.requestPiP === 'boolean') requestPiP(r, batch.requestPiP);
                }
            }
        } finally { draining = false; }
    }

    return {
        drain,
        poll() {
            if (disposed || rvfc) return;
            for (const r of elements.values()) {
                if (r.video && !r.media.paused && !r.media.seeking) report(r);
            }
        },
        get hasVideo() {
            for (const record of elements.values()) if (record.video) return true;
            return false;
        },
        mediaElement(id) { return elements.get(id)?.media ?? null; },
        dispose() {
            if (disposed) return;
            disposed = true;
            for (const id of elements.keys()) remove(id);
            wasm.rune_web_video_enable(0);
        },
    };
}
