import assert from 'node:assert/strict';
import test from 'node:test';
import { printHtml, printPdf, printRgbaPages, printRuneJob } from '../../Sources/Rune/Resources/Web/rune-web-print.mjs';

// Port of upstream platform/web/platform.test.mjs "printPdf, printHtml, and printRgbaPages mount
// hidden iframe, invoke print, and clean up" (26e7915b1), plus the Swift job dispatcher.

class FakeElement {
    constructor(tag) {
        this.tagName = tag;
        this.children = [];
        this.attributes = new Map();
        this.style = {};
        this.parent = null;
    }
    setAttribute(name, value) { this.attributes.set(name, String(value)); }
    getAttribute(name) { return this.attributes.has(name) ? this.attributes.get(name) : null; }
    append(child) { child.parent = this; this.children.push(child); }
    remove() { if (this.parent) this.parent.children = this.parent.children.filter(c => c !== this); this.parent = null; }
}

function withFakeDom(body) {
    const saved = ['document', 'URL', 'setTimeout'].map(k => [k, Object.getOwnPropertyDescriptor(globalThis, k)]);
    const docBody = new FakeElement('body');
    const createdIframes = [];
    const revoked = [];
    let blobUrlCounter = 0;
    class FakeIframe extends FakeElement {
        constructor() {
            super('iframe');
            this.listeners = new Map();
            this.printed = 0;
            this.focused = 0;
            this.winListeners = new Map();
            this.contentWindow = {
                focus: () => { this.focused += 1; },
                print: () => { this.printed += 1; },
                addEventListener: (name, fn) => { this.winListeners.set(name, fn); },
            };
        }
        addEventListener(name, fn) { this.listeners.set(name, fn); }
        fireLoad() { this.listeners.get('load')?.(); }
        fireAfterPrint() { this.winListeners.get('afterprint')?.(); }
    }
    const doc = {
        body: docBody,
        createElement(tag) {
            if (tag === 'iframe') {
                const f = new FakeIframe();
                createdIframes.push(f);
                return f;
            }
            if (tag === 'canvas') {
                return { width: 0, height: 0, getContext() { return { putImageData() {} }; }, toDataURL() { return 'data:image/png;base64,AA=='; } };
            }
            return new FakeElement(tag);
        },
    };
    Object.defineProperty(globalThis, 'document', { value: doc, configurable: true, writable: true });
    Object.defineProperty(globalThis, 'setTimeout', { value: () => 1, configurable: true, writable: true });
    Object.defineProperty(globalThis, 'URL', {
        value: {
            createObjectURL(blob) { blobUrlCounter += 1; return `blob:print-${blobUrlCounter}-${blob.type}`; },
            revokeObjectURL(url) { revoked.push(url); },
        },
        configurable: true,
        writable: true,
    });
    try {
        return body({ body: docBody, createdIframes, revoked });
    } finally {
        for (const [key, desc] of saved) {
            if (desc) Object.defineProperty(globalThis, key, desc);
            else delete globalThis[key];
        }
    }
}

test('printPdf, printHtml, and printRgbaPages mount hidden iframe, invoke print, and clean up', () => {
    withFakeDom(({ body, createdIframes, revoked }) => {
        const pdfOk = printPdf(new Uint8Array([0x25, 0x50, 0x44, 0x46, 0x2d, 0x31, 0x2e, 0x34]), 'Recovery Codes');
        assert.equal(pdfOk, true);
        assert.equal(createdIframes.length, 1);
        const pdfFrame = createdIframes[0];
        assert.equal(pdfFrame.getAttribute('title'), 'Recovery Codes');
        assert.equal(pdfFrame.getAttribute('aria-hidden'), 'true');
        assert.match(pdfFrame.src, /^blob:print-1-application\/pdf$/);
        pdfFrame.fireLoad();
        assert.equal(pdfFrame.focused, 1);
        assert.equal(pdfFrame.printed, 1);
        pdfFrame.fireAfterPrint();
        assert.equal(body.children.includes(pdfFrame), false);
        assert.deepEqual(revoked, ['blob:print-1-application/pdf']);

        const htmlOk = printHtml('<html><body><p>Codes</p></body></html>');
        assert.equal(htmlOk, true);
        const htmlFrame = createdIframes[1];
        assert.match(htmlFrame.srcdoc, /<p>Codes<\/p>/);
        htmlFrame.fireLoad();
        assert.equal(htmlFrame.printed, 1);
        htmlFrame.fireAfterPrint();
        assert.equal(body.children.includes(htmlFrame), false);

        const dims = new Uint32Array([2, 2, 1, 1]);
        const buffers = [new Uint8Array(16).fill(255), new Uint8Array(4).fill(128)];
        const pagesOk = printRgbaPages(dims, buffers, '@page { size: 612pt 792pt; }', 'Pages');
        assert.equal(pagesOk, true);
        const pagesFrame = createdIframes[2];
        assert.match(pagesFrame.srcdoc, /<title>Pages<\/title>/);
        assert.equal((pagesFrame.srcdoc.match(/class="rune-print-page"/g) || []).length, 2);
        pagesFrame.fireLoad();
        assert.equal(pagesFrame.printed, 1);
        pagesFrame.fireAfterPrint();
        assert.equal(body.children.includes(pagesFrame), false);
    });
});

test('printRuneJob dispatches host jobs with base64 payloads and rejects unknown kinds', () => {
    withFakeDom(({ createdIframes }) => {
        assert.equal(printRuneJob({ kind: 'pdf', pdf: 'JVBERg==', title: 'T' }), true);
        assert.equal(createdIframes[0].getAttribute('title'), 'T');
        assert.equal(printRuneJob({ kind: 'html', html: '<p>x</p>' }), true);
        assert.equal(createdIframes[1].srcdoc, '<p>x</p>');
        assert.equal(printRuneJob({ kind: 'pages', pages: [{ width: 1, height: 1, rgba: '/////w==' }], css: 'c', title: 'P' }), true);
        assert.match(createdIframes[2].srcdoc, /<style data-rune-print>c<\/style>/);
        assert.equal(printRuneJob({ kind: 'pages', pages: [] }), false);
        assert.equal(printRuneJob({ kind: 'nope' }), false);
        assert.equal(printRuneJob(null), false);
    });
});

test('without a document body nothing prints', () => {
    const saved = Object.getOwnPropertyDescriptor(globalThis, 'document');
    Object.defineProperty(globalThis, 'document', { value: { body: null }, configurable: true, writable: true });
    try {
        assert.equal(printHtml('<p></p>'), false);
        assert.equal(printRgbaPages(new Uint32Array([1, 1]), [new Uint8Array(4)], '', ''), false);
    } finally {
        if (saved) Object.defineProperty(globalThis, 'document', saved);
        else delete globalThis.document;
    }
});
