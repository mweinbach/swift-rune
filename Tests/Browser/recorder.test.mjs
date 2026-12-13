import assert from 'node:assert/strict';
import test from 'node:test';
import {
    createRuneRecorderHost, recordingError, recordingMeter, recordingPermission
} from '../../Sources/Rune/Resources/Web/rune-web-recorder.mjs';

const candidates = ['audio/webm;codecs=opus', 'audio/webm', 'audio/mp4'];
const settle = () => new Promise(resolve => setImmediate(resolve));

function harness() {
    const events = [], queue = [], blobs = new Map(), media = [], constraints = [], tracks = [];
    const timeouts = new Set(), intervals = new Set();
    let time = 0, disposed = 0;
    class Recorder {
        static isTypeSupported(type) { return type === 'audio/webm'; }
        constructor(stream, init) {
            this.stream = stream;
            this.mimeType = init?.mimeType;
            media.push(this);
        }
        start(ms) { assert.equal(ms, 100); this.state = 'recording'; }
        pause() { this.state = 'paused'; }
        resume() { this.state = 'recording'; }
        stop() { this.state = 'inactive'; }
        push(text) { this.ondataavailable?.({data: new Blob([text])}); }
    }
    class Meter {
        createAnalyser() {
            return {getFloatTimeDomainData: data => { data[5] = 0.5; data[10] = -0.75; data[27] = NaN; }};
        }
        createMediaStreamSource() { return {connect() {}, disconnect() {}}; }
        resume() {}
        close() {}
    }
    const device = () => {
        const track = {stopped: 0, stop() { this.stopped++; }};
        tracks.push(track);
        return {getTracks: () => [track], getAudioTracks: () => [track]};
    };
    const view = {
        MediaRecorder: Recorder, Blob, AudioContext: Meter,
        isSecureContext: true,
        performance: {now() { return time; }},
        setInterval(fn, ms) { assert.equal(ms, 33); intervals.add(fn); return fn; },
        clearInterval(fn) { intervals.delete(fn); },
        setTimeout(fn, ms) { assert.equal(ms, 2000); timeouts.add(fn); return fn; },
        clearTimeout(fn) { timeouts.delete(fn); },
        URL: {
            createObjectURL(blob) {
                const url = 'blob:https://example.test/' + blobs.size;
                blobs.set(url, blob);
                return url;
            },
            revokeObjectURL(url) { blobs.delete(url); }
        },
        navigator: {
            permissions: {async query({name}) { assert.equal(name, 'microphone'); return {state: 'prompt'}; }},
            mediaDevices: {async getUserMedia(request) { constraints.push(request); return device(); }},
        },
    };
    const buffer = new ArrayBuffer(16384);
    const wasm = {
        memory: {buffer},
        rune_web_buffer: () => 0,
        rune_web_recorder_next() {
            if (!queue.length) return 0;
            const payload = new TextEncoder().encode(JSON.stringify(queue.splice(0)));
            new Uint8Array(buffer).set(payload);
            return payload.length;
        },
        rune_web_recorder_event(count) {
            if (!count) { disposed++; return 1; }
            events.push(JSON.parse(new TextDecoder().decode(new Uint8Array(buffer, 0, count))));
            return 1;
        },
    };
    const host = createRuneRecorderHost(wasm, {doc: {defaultView: view}, wake() {}});
    function issue(kind, id = 1, extra = {}) {
        queue.push({kind, id, candidates, ...extra});
        host.drain();
    }
    return {view, host, device, issue, media, constraints, tracks, events, blobs, timeouts, intervals,
        advance(ms) { time += ms; }, get disposed() { return disposed; }};
}

test('permission, error and time-domain meter semantics', () => {
    assert.equal(createRuneRecorderHost({}, {}), null);
    for (const [value, expected] of [[' granted ', 'granted'], ['denied', 'denied'], ['prompt', 'undetermined'], ['?', 'undetermined']]) {
        assert.equal(recordingPermission(value), expected);
    }
    for (const [name, term] of [['NotAllowedError', 'denied'], ['PermissionDeniedError', 'denied'],
        ['OverconstrainedError', 'connected'], ['DevicesNotFoundError', 'connected'], ['NotFoundError', 'connected'],
        ['NotReadableError', 'in use'], ['TrackStartError', 'in use'], ['SecurityError', 'HTTPS'],
        ['AbortError', 'interrupted'], ['Other', 'open']]) {
        const message = recordingError({name, message: '  details '});
        assert.ok(message.includes(term) && message.endsWith(': details'), message);
    }
    assert.deepEqual(recordingMeter([]), {peak: 0, meanSquare: 0});
    assert.deepEqual(recordingMeter([-1, 0.5, NaN, Infinity]), {peak: 1, meanSquare: 0.3125});
});

test('final blob retains the last dataavailable, excludes pauses, and cleans up once', async () => {
    const h = harness();
    h.issue('query', 0);
    h.issue('request', 1);
    await settle();
    assert.equal(h.events.at(-1).permission, 'granted');
    assert.equal(h.tracks[0].stopped, 1);
    h.issue('start', 2, {device: 'microphone'});
    await settle();
    assert.deepEqual(h.constraints[1], {audio: {deviceId: {exact: 'microphone'}}});
    const [recorder] = h.media;
    assert.equal(recorder.mimeType, 'audio/webm');
    assert.equal(h.events.at(-1).kind, 'began');
    for (const tick of h.intervals) tick();
    assert.equal(h.events.at(-1).peak, 0.75);
    recorder.push('head');
    h.advance(210);
    h.issue('pause', 2);
    h.advance(5000);
    h.issue('resume', 2);
    h.advance(70);
    h.issue('stop', 2);
    assert.equal(h.intervals.size, 0);
    assert.equal(h.timeouts.size, 1);
    assert.equal(h.blobs.size, 0);
    h.advance(1000);
    recorder.push('tail');
    const late = recorder.onstop;
    late();
    late();
    const saved = h.events.at(-1);
    assert.equal(saved.kind, 'stopped');
    assert.equal(saved.duration, 0.28);
    assert.equal(await h.blobs.get(saved.url).text(), 'headtail');
    assert.equal(h.blobs.size, 1);
    assert.equal(h.tracks[1].stopped, 1);
    assert.equal(h.tracks[1].onended, null);
    assert.equal(h.timeouts.size, 0);
    assert.equal(h.events.filter(e => e.kind === 'stopped').length, 1);
    h.host.dispose();
    h.host.dispose();
    assert.equal(h.disposed, 1);
    assert.equal(h.blobs.size, 0);
});

test('bounded stop recovers partial chunks or reports an empty timeout', async () => {
    for (const partial of [false, true]) {
        const h = harness();
        h.issue('start');
        await settle();
        if (partial) h.media[0].push('partial');
        h.issue('stop');
        for (const finish of h.timeouts) finish();
        assert.equal(h.events.at(-1).kind, partial ? 'stopped' : 'failed');
        assert.equal(h.tracks[0].stopped, 1);
        assert.equal(h.intervals.size, 0);
        assert.equal(h.timeouts.size, 0);
        h.host.dispose();
    }
});

test('an interruption saves the matching track only, then supports explicit revocation', async () => {
    const h = harness(), other = harness();
    for (const host of [h, other]) host.issue('start');
    await settle();
    h.tracks[0].onended();
    h.media[0].push('partial');
    h.media[0].onstop();
    const event = h.events.at(-1);
    assert.equal(event.kind, 'interrupted');
    assert.equal(await h.blobs.get(event.url).text(), 'partial');
    h.issue('revoke', 0, {url: event.url});
    assert.equal(h.blobs.size, 0);
    h.host.dispose();
    assert.equal(other.media[0].state, 'recording');
    other.issue('cancel');
    assert.equal(other.tracks[0].stopped, 1);
    assert.equal(other.media[0].onstop, null);
    assert.equal(other.intervals.size, 0);
    other.host.dispose();
});

test('pending permission and session teardown stop late tracks without dispatching', async () => {
    for (const action of ['cancel', 'dispose']) {
        const h = harness();
        let resolve;
        h.view.navigator.mediaDevices.getUserMedia = () => new Promise(accept => { resolve = accept; });
        h.issue('start');
        if (action === 'cancel') h.issue('cancel');
        else h.host.dispose();
        resolve(h.device());
        await settle();
        assert.equal(h.events.length, 1);
        assert.equal(h.tracks[0].stopped, 1);
        assert.equal(h.media.length, 0);
        h.host.dispose();
    }
});

test('temporary device loss and denied permission report distinct failures', async () => {
    const h = harness();
    h.view.navigator.mediaDevices.getUserMedia = async () => { throw Object.assign(Error('busy'), {name: 'NotReadableError'}); };
    h.issue('start');
    await settle();
    assert.match(h.events.at(-1).message, /in use.*busy/);
    assert.equal(h.events.at(-1).permission, undefined);
    h.view.navigator.mediaDevices.getUserMedia = async () => { throw Object.assign(Error('denied'), {name: 'NotAllowedError'}); };
    h.issue('request', 2);
    await settle();
    assert.equal(h.events.at(-1).permission, 'denied');
    h.host.dispose();
});
