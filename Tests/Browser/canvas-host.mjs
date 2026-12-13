// Small DOM and reactor for mounting the production host without a real GPU.
import { mountRuneBrowser } from '../../Sources/Rune/Resources/Web/rune-web.mjs';

export function replace(t, object, name, value) {
    const original = Object.getOwnPropertyDescriptor(object, name);
    Object.defineProperty(object, name, {configurable:true, writable:true, value});
    t.after(() => {
        if (original) Object.defineProperty(object, name, original);
        else delete object[name];
    });
}

class Element extends EventTarget {
    constructor(tag = 'div', ownerDocument) {
        super();
        this.ownerDocument = ownerDocument;
        this.style = {
            getPropertyValue(k) { return this[k] ?? ''; },
            setProperty(k, v) { this[k] = v; },
            getPropertyPriority() { return ''; }
        };
        Object.assign(this, {nodeType:1, tagName:tag.toUpperCase(), value:'', isConnected:true,
            width:300, height:180, clientWidth:300, clientHeight:180,
            children:[], attributes:new Map(), dataset:{}});
    }
    append(...nodes) {
        for (const node of nodes) {
            this.children.push(node);
            node.parentElement = node.parentNode = this;
        }
    }
    prepend(node) { this.append(node); }
    remove() {
        if (this.parentNode) this.parentNode.children = this.parentNode.children.filter(node => node !== this);
        this.parentElement = this.parentNode = null;
        this.isConnected = false;
    }
    contains(node) {
        for (; node; node = node.parentNode) if (node === this) return true;
        return false;
    }
    getBoundingClientRect() {
        return {left:10, top:20, width:this.clientWidth, height:this.clientHeight,
            right:10 + this.clientWidth, bottom:20 + this.clientHeight};
    }
    getRootNode() { return this.ownerDocument; }
    hasAttribute(key) { return this.attributes.has(key); }
    getAttribute(key) { return this.attributes.get(key) ?? null; }
    setAttribute(key, value) { this.attributes.set(key, value); }
    removeAttribute(key) { this.attributes.delete(key); }
    focus() { this.ownerDocument.activeElement = this; }
    blur() { this.ownerDocument.activeElement = this.ownerDocument.body; }
    setSelectionRange(a, b) { this.selectionStart = a; this.selectionEnd = b; }
    querySelector() { return null; }
    querySelectorAll() { return []; }
    getContext(kind) { return kind === '2d' ? {} : null; }
    matches() { return false; }
    closest() { return null; }
}

export function setup(t) {
    let session;
    t.after(() => session?.dispose());
    const doc = new Element('document'), win = new Element('window', doc);
    Object.assign(doc, {defaultView:win, documentElement:new Element('html', doc), body:new Element('body', doc),
        createElement:name => new Element(name, doc), hasFocus:() => true, getElementById:() => null,
        visibilityState:'visible', hidden:false, title:'Test'});
    doc.documentElement.append(doc.body);
    const canvas = doc.createElement('canvas');
    doc.body.append(canvas);
    canvas.focus();
    let token = 0;
    const frames = new Map(), observers = new Set();
    const requestAnimationFrame = callback => { frames.set(++token, callback); return token; };
    const cancelAnimationFrame = id => frames.delete(id);
    const matchMedia = () => Object.assign(new Element(), {matches:false});
    const getComputedStyle = () => ({height:'180px', width:'300px', paddingTop:'0px', fontSize:'16px', position:'relative'});
    class ResizeObserver {
        constructor(callback) { this.callback = callback; }
        observe(target) { if (target === canvas) observers.add(this.callback); }
        disconnect() { observers.delete(this.callback); }
    }
    Object.assign(win, {devicePixelRatio:1, innerHeight:180, innerWidth:300, document:doc,
        location:{href:'https://example.invalid/'}, getComputedStyle, requestAnimationFrame, cancelAnimationFrame,
        navigator:globalThis.navigator, matchMedia, ResizeObserver});
    const globals = {document:doc, window:win, requestAnimationFrame, cancelAnimationFrame, Node:Element,
        Element, HTMLElement:Element, HTMLCanvasElement:Element, getComputedStyle, matchMedia, ResizeObserver,
        CSS:{supports() { return false; }}, location:win.location};
    for (const [name, value] of Object.entries(globals)) replace(t, globalThis, name, value);
    function resize(width, height) {
        canvas.clientWidth = width;
        canvas.clientHeight = height;
        for (const callback of observers) callback([{target:canvas}]);
    }
    async function flush() {
        await new Promise(resolve => setTimeout(resolve, 1));
        const pending = [...frames.values()];
        frames.clear();
        for (const callback of pending) callback(performance.now());
        await new Promise(resolve => setTimeout(resolve, 1));
    }
    async function mount(config, overrides, backend) {
        const memory = new WebAssembly.Memory({initial:1});
        const wasm = {
            memory, rune_web_enable() {}, __main_void:() => 0, rune_web_buffer:() => 16,
            rune_web_event:() => 1,
            rune_web_config() {
                const bytes = new TextEncoder().encode(JSON.stringify(config));
                new Uint8Array(memory.buffer).set(bytes, 16);
                return bytes.length;
            },
            rune_web_frame:() => 0, rune_web_resize:() => 0, rune_web_poll:() => 0, rune_web_next_wake:() => -1,
            rune_web_field:() => 0, rune_web_dispose() {}, rune_web_clipboard:() => 0, ...overrides
        };
        session = mountRuneBrowser(canvas, {exports:wasm}, {backend});
        await session.ready;
        return session;
    }
    doc.getElementById = id => id === 'part' ? canvas : null;
    return {doc, win, canvas, mount, flush, resize};
}
