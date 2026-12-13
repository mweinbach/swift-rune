import assert from 'node:assert/strict';
import test from 'node:test';
import {mountFullScreen} from '../../Sources/Rune/Resources/Web/rune-web-fullscreen.mjs';

function setup(embedded = false, initiallyActive = false) {
    const doc = new EventTarget(), controller = new AbortController(), sent = [], calls = [];
    function requestFullscreen() { calls.push(this); }
    doc.documentElement = {requestFullscreen};
    doc.body = {};
    doc.exitFullscreen = requestFullscreen;
    const canvas = {ownerDocument:doc,parentElement:{requestFullscreen},requestFullscreen};
    doc.fullscreenElement = initiallyActive ? doc.documentElement : null;
    const apply = mountFullScreen(canvas,embedded,controller.signal,event=>sent.push(event.active));
    return {doc,canvas,calls,sent,apply,controller};
}

test('fullscreen applies in the input turn and changes reported state on confirmation only', () => {
    const {doc,calls,sent,apply,controller} = setup();
    apply(2);
    assert.deepEqual(calls,[doc.documentElement]);
    assert.deepEqual(sent,[]);
    doc.fullscreenElement = doc.documentElement;
    doc.dispatchEvent(new Event('fullscreenchange'));
    doc.dispatchEvent(new Event('webkitfullscreenchange'));
    apply(2);
    assert.equal(calls.length,1);
    apply(1);
    assert.deepEqual(calls,[doc.documentElement,doc]);
    assert.deepEqual(sent,[true]);
    doc.fullscreenElement = null;
    doc.dispatchEvent(new Event('fullscreenchange'));
    assert.deepEqual(sent,[true,false]);
    controller.abort();
    apply(2);
    assert.equal(calls.length,2);
});

test('embedded canvases target their own parent and cannot exit a sibling fullscreen', () => {
    const {doc,canvas,calls,sent,apply} = setup(true);
    doc.fullscreenElement = doc.documentElement;
    apply(3);
    assert.equal(calls.length,0);
    apply(2);
    assert.deepEqual(calls,[canvas.parentElement]);
    doc.fullscreenElement = canvas;
    doc.dispatchEvent(new Event('fullscreenchange'));
    assert.deepEqual(sent,[true]);
    doc.fullscreenElement = null;
    doc.dispatchEvent(new Event('fullscreenchange'));
    canvas.parentElement = null;
    apply(1);
    assert.deepEqual(calls,[calls[0],canvas]);
});

test('an initial fullscreen state is replayed and refused requests leave state untouched', async () => {
    const {doc,calls,sent,apply} = setup(false,true);
    await Promise.resolve();
    assert.deepEqual(sent,[true]);
    doc.fullscreenElement = null;
    doc.dispatchEvent(new Event('fullscreenchange'));
    doc.fullscreenEnabled = false;
    apply(2);
    assert.equal(calls.length,0);
    doc.webkitFullscreenEnabled = true;
    delete doc.documentElement.requestFullscreen;
    doc.documentElement.webkitRequestFullscreen = () => Promise.reject(new Error('not allowed'));
    apply(2);
    await Promise.resolve();
    assert.deepEqual(sent,[true,false]);
});
