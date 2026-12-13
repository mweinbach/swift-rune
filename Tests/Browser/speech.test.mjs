import test from 'node:test';
import assert from 'node:assert/strict';
import {createRuneSpeechImports, disposeRuneSpeech} from '../../Sources/Rune/Resources/Web/rune-web-speech.mjs';

class VoiceDriver {
    listeners = new Set();
    spoken = [];
    cancelled = 0;
    addEventListener(type, f) { assert.equal(type, 'voiceschanged'); this.listeners.add(f); }
    removeEventListener(type, f) { assert.equal(type, 'voiceschanged'); this.listeners.delete(f); }
    getVoices() { return [{name: 'Alex', voiceURI: 'en-1', lang: 'en-US', default: true, localService: true}, {name: 'Other'}]; }
    speak(utterance) { this.spoken.push(utterance); }
    pause() { this.spoken.at(-1)?.onpause(); }
    resume() { this.spoken.at(-1)?.onresume(); }
    cancel() { this.cancelled++; }
}

function fixture(driver, event) {
    const memory = new WebAssembly.Memory({initial: 1});
    const host = {speechSynthesis: driver, SpeechSynthesisUtterance: class { constructor(text) { this.text = text; } }};
    const imports = createRuneSpeechImports(() => ({memory, rune_web_speech_event: event}), {defaultView: host});
    function command(op, key = 1, low = 0, high = 0) {
        const body = JSON.stringify({text: 'Hi 😀!', rate: 1.25, pitch: 0.8, volume: 0.5, language: 'en-US', voice: 'en-1'});
        const bytes = new TextEncoder().encode(body);
        new Uint8Array(memory.buffer).set(bytes);
        return imports.command(op, key, low, high, 0, bytes.length);
    }
    function read(size) {
        assert.equal(imports.read(0, size), 1);
        return new TextDecoder().decode(new Uint8Array(memory.buffer, 0, size));
    }
    return {memory, host, command, read};
}

test('speech is inert without the opt-in export, service, or utterance constructor', () => {
    const driver = new VoiceDriver();
    assert.equal(fixture(driver).command(0), 0);
    assert.equal(driver.listeners.size, 0);
    assert.equal(fixture(null, () => {}).command(0), 0);
    const f = fixture(driver, () => {});
    assert.equal(f.command(0), 1);
    delete f.host.SpeechSynthesisUtterance;
    assert.equal(f.command(2), 0);
    f.command(6);
    assert.equal(driver.listeners.size, 0);
    assert.equal(driver.cancelled, 0);
});

test('voice ids, 64-bit utterance ids, UTF-16 boundaries, and nested completion', () => {
    const driver = new VoiceDriver(), events = [];
    const f = fixture(driver, (...args) => {
        events.push(args);
        if (args[1] === 6) f.command(2, 1, 4321);
    });
    assert.equal(f.command(0), 1);
    for (const f of driver.listeners) f();
    const voices = JSON.parse(f.read(f.command(1)));
    assert.deepEqual(voices[0], {id:'en-1', name:'Alex', language:'en-US', isDefault:true, localService:true});
    assert.equal(voices[1].id, 'Other');
    assert.equal(f.command(2, 1, 1234, 77), 1);
    const first = driver.spoken[0], oldEnd = first.onend;
    assert.equal(first.text, 'Hi 😀!');
    assert.equal(first.voice.voiceURI, 'en-1');
    assert.equal(first.lang, 'en-US');
    assert.deepEqual([first.rate, first.pitch, first.volume], [1.25, 0.8, 0.5]);
    first.onstart();
    first.onboundary({name:'word', charIndex:3});
    first.onboundary({name:'sentence', charIndex:0, charLength:0});
    first.onboundary({name:'sentence', charIndex:0, charLength:6});
    f.command(3);
    f.command(4);
    first.onend();
    oldEnd();
    assert.equal(first.onstart, null);
    assert.deepEqual(events.map(e => e[1]), [0, 1, 2, 3, 4, 5, 6]);
    assert.deepEqual(events[2], [1, 2, 1234, 77, 3, 0]);
    assert.equal(driver.spoken.length, 2);
    driver.spoken[1].onerror({error:'synthesis-failed'});
    assert.equal(events.at(-1)[1], 8);
    assert.equal(f.read(events.at(-1)[5]), 'synthesis-failed');
    disposeRuneSpeech(f.memory);
    assert.equal(driver.cancelled, 0);
});

test('reactor teardown detaches owned handlers without cancelling for idle siblings', () => {
    const driver = new VoiceDriver(), a = [], b = [];
    const first = fixture(driver, (...args) => a.push(args));
    const second = fixture(driver, (...args) => b.push(args));
    first.command(0);
    second.command(0);
    second.command(2);
    disposeRuneSpeech(first.memory);
    assert.equal(driver.listeners.size, 1);
    assert.equal(driver.cancelled, 0);
    driver.spoken[0].onerror({error:'interrupted'});
    assert.equal(b.at(-1)[1], 7);
    second.command(2);
    const late = driver.spoken.at(-1).onend;
    disposeRuneSpeech(second.memory);
    disposeRuneSpeech(second.memory);
    late();
    assert.equal(driver.cancelled, 1);
    assert.equal(driver.listeners.size, 0);
    assert.equal(a.length, 0);
    assert.equal(b.length, 1);
});
