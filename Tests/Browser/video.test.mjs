import test from 'node:test';
import assert from 'node:assert/strict';
import {createRuneVideoHost} from '../../Sources/Rune/Resources/Web/rune-web-video.mjs';
import {decodeWebSurfaces} from '../../Sources/Rune/Resources/Web/rune-web-packet.mjs';

class MockTrack extends EventTarget {
    track = Object.assign(new EventTarget(), {mode: 'disabled', activeCues: []});
    remove() { this.removed = true; }
}

class MockMedia extends EventTarget {
    constructor(kind) { super(); this.kind = kind; }
    readyState = 0;
    duration = NaN;
    currentTime = 0;
    paused = true;
    attributes = {};
    tracks = [];
    requests = 0;
    cancellations = 0;
    pipRequests = 0;
    load() { this.loaded = this.src; }
    pause() { this.paused = true; }
    play() {
        if (this.playError) return Promise.reject(this.playError);
        this.paused = false;
        return Promise.resolve();
    }
    fastSeek(time) { this.fast = time; throw Error('fastSeek unsupported'); }
    setAttribute(key, value) { this.attributes[key] = value; }
    removeAttribute(key) { delete this[key]; }
    appendChild(child) { this.tracks.push(child); }
    requestVideoFrameCallback(callback) { this.callback = callback; return ++this.requests; }
    cancelVideoFrameCallback() { this.callback = null; this.cancellations++; }
    requestPictureInPicture() { this.pipRequests++; return Promise.resolve(); }
}

function fixture({rvfc = true, stream, maxRead = Infinity} = {}) {
    const data = new Uint8Array(200_000), encoder = new TextEncoder(), decoder = new TextDecoder();
    const batches = [], events = [], flags = [], blobs = [], revoked = [], reads = [];
    let wakes = 0;
    const doc = {
        pictureInPictureEnabled: true,
        defaultView: {
            HTMLVideoElement: rvfc ? MockMedia : class {},
            Blob, URL: {createObjectURL(blob) { blobs.push(blob); return 'blob:fixture'; },
                revokeObjectURL(url) { revoked.push(url); }}
        },
        createElement(kind) { return kind === 'track' ? new MockTrack() : new MockMedia(kind); },
        exitPictureInPicture() { this.exited = true; return Promise.resolve(); }
    };
    const wasm = {
        memory: {buffer: data.buffer},
        rune_web_buffer: () => 0,
        rune_web_video_enable(value) { flags.push(value); },
        rune_web_video_next() {
            if (!batches.length) return 0;
            const bytes = encoder.encode(JSON.stringify(batches.splice(0)));
            data.set(bytes);
            return bytes.length;
        },
        rune_web_video_event(count) {
            events.push(JSON.parse(decoder.decode(data.subarray(0, count))));
            return 1;
        },
        rune_web_video_stream(id, offset, count) {
            reads.push([id, offset, count]);
            if (!stream) return -1;
            const bytes = stream.subarray(offset, offset + Math.min(count, maxRead));
            data.set(bytes);
            return bytes.length;
        }
    };
    const host = createRuneVideoHost(wasm, {doc, wake: () => wakes++});
    let seq = 0;
    function send(commands, attrs = {}) {
        batches.push({id: 1, commands: commands.map(command => ({id: 1, seq: ++seq, ...command})), ...attrs});
        host.drain();
    }
    const create = (kind = 'video', attrs) => send([{op: 'create', kind, url: 'clip', muted: true, volume: 0.75}], attrs);
    const media = () => host.mediaElement(1);
    return {create, media, send, host, doc, events, flags, blobs, revoked, reads, wakes: () => wakes};
}

test('video hooks are optional, and concurrent reactors own disjoint media elements', t => {
    assert.equal(createRuneVideoHost({}, {}), null);
    const a = fixture(), b = fixture({rvfc: false});
    t.after(() => { a.host.dispose(); b.host.dispose(); });
    a.create();
    b.create('audio');
    assert.deepEqual(a.flags, [15]);
    assert.deepEqual(b.flags, [5]);
    const video = a.media(), audio = b.media();
    assert.notEqual(video, audio);
    assert.equal(video.crossOrigin, 'anonymous');
    assert.equal(video.preload, 'metadata');
    assert.equal(video.muted, true);
    assert.equal(video.defaultMuted, true);
    assert.equal(video.volume, 0.75);
    assert.equal(video.attributes.playsinline, '');
    assert.equal(audio.attributes.playsinline, undefined);
    assert.equal(audio.kind, 'audio');
    audio.dispatchEvent(new Event('resize'));
    assert.deepEqual(b.events, []);
    a.host.dispose();
    a.host.dispose();
    assert.deepEqual(a.flags, [15, 0]);
    assert.equal(a.media(), null);
    assert.equal(video.src, undefined);
    video.dispatchEvent(new Event('error'));
    assert.equal(a.wakes(), 0);
    assert.equal(b.media(), audio);
    audio.dispatchEvent(new Event('loadedmetadata'));
    assert.equal(b.wakes(), 1);
});

test('playing, seeking, callback rearming and stale rejection after replacement', async t => {
    const f = fixture();
    t.after(() => f.host.dispose());
    f.create();
    const media = f.media();
    Object.assign(media, {readyState: 3, videoWidth: 320, videoHeight: 240, duration: Infinity});
    media.dispatchEvent(new Event('loadeddata'));
    assert.equal(f.events[0].infiniteDuration, true);
    assert.deepEqual(f.events[0].fields, [1, 1, 3, null, 320, 240, 0, 4, 0, 0, null, 1]);
    f.send([{op: 'play', playId: 8}, {op: 'requestFrame'}, {op: 'requestFrame'}]);
    assert.equal(media.requests, 1);
    media.callback(0, {mediaTime: 0.75});
    assert.deepEqual(f.events.at(-1).fields, [1, 4, 3, null, 320, 240, 0, 0, 0, 1, 0.75, 1]);
    f.send([{op: 'requestFrame'}, {op: 'cancelFrame'}, {op: 'pause'}, {op: 'seek', at: 2, fast: true}]);
    assert.deepEqual([media.requests, media.cancellations, media.paused, media.fast, media.currentTime], [2, 1, true, 2, 2]);
    media.playError = new DOMException('gesture required', 'NotAllowedError');
    f.send([{op: 'play', playId: 10}]);
    await Promise.resolve();
    assert.deepEqual(f.events.at(-1), {id: 1, kind: 'playError', playID: 10, name: 'NotAllowedError', message: 'gesture required'});
    f.send([{op: 'play', playId: 11}]);
    f.create();
    await Promise.resolve();
    assert.notEqual(f.media(), media);
    assert.equal(f.events.length, 3);
});

test('WebVTT cues, track revisions and opt-in native PiP captions', t => {
    const f = fixture();
    t.after(() => f.host.dispose());
    const en = {id: 2, revision: 1, language: 'en', label: 'English', url: 'en.vtt'};
    const fr = {id: 3, revision: 2, language: 'fr', url: 'fr.vtt'};
    const selection = {tracks: [en, fr], activeTrack: 2, pipNativeCaptions: true};
    f.create('video', selection);
    const media = f.media(), [first, second] = media.tracks;
    assert.deepEqual([first.track.mode, second.track.mode, first.label, first.srclang], ['hidden', 'disabled', 'English', 'en']);
    first.track.activeCues = [{text: 'One'}, {text: 'Two'}];
    first.track.dispatchEvent(new Event('cuechange'));
    assert.deepEqual(f.events.at(-1), {id: 1, kind: 'cues', trackID: 2, revision: 1, cues: ['One', 'Two']});
    f.send([], {requestPiP: true});
    assert.equal(media.pipRequests, 1);
    assert.equal(first.track.mode, 'hidden');
    media.dispatchEvent(new Event('enterpictureinpicture'));
    assert.equal(first.track.mode, 'showing');
    assert.deepEqual(f.events.at(-1), {id: 1, kind: 'pip', active: true});
    f.send([], {...selection, activeTrack: 3});
    assert.equal(second.track.mode, 'showing');
    assert.equal(first.track.mode, 'disabled');
    f.send([], {...selection, tracks: [{...en, revision: 3, url: 'en2.vtt'}]});
    assert.ok(first.removed && second.removed);
    assert.equal(media.tracks[2].track.mode, 'showing');
    const n = f.events.length;
    first.track.dispatchEvent(new Event('cuechange'));
    first.dispatchEvent(new Event('load'));
    assert.equal(f.events.length, n);
    f.doc.pictureInPictureElement = media;
    f.send([], {requestPiP: false});
    assert.ok(f.doc.exited);
    media.dispatchEvent(new Event('leavepictureinpicture'));
    assert.equal(media.tracks[2].track.mode, 'hidden');
    f.send([], {dispose: true});
    assert.equal(f.media(), null);
    assert.ok(media.tracks[2].removed);
});

test('bounded stream copies support short reads and revoke the object URL exactly once', async t => {
    const stream = Uint8Array.from({length: 300_013}, (_, i) => i & 255);
    const f = fixture({stream, maxRead: 70_000});
    t.after(() => f.host.dispose());
    f.create('video', {stream: {length: stream.length, mime: 'video/webm'}});
    assert.equal(f.media().src, 'blob:fixture');
    assert.equal(f.blobs[0].type, 'video/webm');
    assert.deepEqual(new Uint8Array(await f.blobs[0].arrayBuffer()), stream);
    assert.deepEqual(f.reads.map(r => r[1]), [0, 70000, 140000, 210000, 280000]);
    assert.ok(f.reads.every(r => r[2] <= 131072));
    f.send([{op: 'remove'}]);
    f.host.dispose();
    assert.deepEqual(f.revoked, ['blob:fixture']);
});

test('premature EOF fails, without routing malformed media to the network', t => {
    const f = fixture({stream: new Uint8Array(3)});
    t.after(() => f.host.dispose());
    f.create('audio', {stream: {length: 10, mime: 'audio/wav'}});
    assert.equal(f.media().src, undefined);
    assert.equal(f.events[0].fields[8], 4);
    assert.match(f.events[0].message, /Failed to read/);
    assert.equal(f.blobs.length, 0);
});

test('packet marker carries the element ID without pixel payloads and rejects malformed descriptors', () => {
    const words = new Uint32Array(62);
    words.set([0, 11, 0, 4, 0, 32, 24, 0x40000003, 7, 0]);
    const read = () => decodeWebSurfaces(words.buffer, 0, words.byteLength, 1)[0];
    assert.equal(read().videoElementID, 7);
    assert.equal(read().primary.byteLength, 0);
    assert.equal(read().chroma.byteLength, 0);
    for (const invalid of [[0x40000003, 0, 0], [0x40000003, 7, 1], [0xc0000003, 7, 0], [0x40000001, 7, 0]]) {
        words.set(invalid, 7);
        assert.throws(read, /video element/);
    }
});

test('overlapping cues are capped, normalized, deduplicated and refreshed by media events', t => {
    const f = fixture();
    t.after(() => f.host.dispose());
    f.create('video', {tracks: [{id: 1, revision: 4, language: 'en', url: 'clip.vtt'}], activeTrack: 1});
    const track = f.media().tracks[0].track;
    track.activeCues = [{}, {text: ''}, ...Array(9000).fill({text: 'A'})];
    f.media().dispatchEvent(new Event('seeked'));
    assert.equal(f.events.at(-1).cues.length, 4094);
    const n = f.events.length;
    track.dispatchEvent(new Event('cuechange'));
    assert.equal(f.events.length, n);
    track.activeCues = null;
    track.dispatchEvent(new Event('cuechange'));
    assert.deepEqual(f.events.at(-1).cues, []);
});
