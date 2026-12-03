import { mountRuneDrop } from './rune-web-drop.mjs';
// Native clipboard events grant synchronous access for that action. A Rune button's
// Tx clipboard request uses the Async Clipboard API during the originating user gesture,
// falling back to a temporary off-screen `<textarea>` + `document.execCommand('copy')`
// when plain text is available and the Clipboard API is absent or rejected (#2585).
const textForms = [['text/plain', 'text'], ['text/html', 'html'], ['text/rtf', 'rtf']];
const MAX_IMAGE_BYTES = 32 * 1024 * 1024;
const MAX_IMAGE_PIXELS = 64 * 1024 * 1024;
const MAX_WEB_FILES = 32;
const MAX_DROP_TEXT = 1048576;

const webFiles = new Map();
let nextWebFile = 1;

export function offerWebFiles(files) {
    const out = [];
    for (const file of [...(files ?? [])].slice(0, MAX_WEB_FILES)) {
        const id = nextWebFile++;
        webFiles.set(id, { file, claimed: false });
        out.push({ id, name: file.name ?? '', type: file.type ?? '', size: file.size ?? 0 });
    }
    return out;
}

export function settleWebFiles(offered) {
    for (const { id } of offered ?? []) {
        if (webFiles.get(id)?.claimed === false) webFiles.delete(id);
    }
}

export function claimWebFile(id) {
    const entry = webFiles.get(id);
    if (!entry || entry.claimed) return false;
    entry.claimed = true;
    return true;
}

export function webFile(id) { return webFiles.get(id)?.file; }

export function releaseWebFile(id) { webFiles.delete(id); }

export async function readWebFile(id, max = MAX_IMAGE_BYTES) {
    const file = webFiles.get(id)?.file;
    return file && file.size <= max ? new Uint8Array(await file.arrayBuffer()) : undefined;
}

function base64(bytes) {
    const chunks = [];
    for (let i = 0; i < bytes.length; i += 16384)
        chunks.push(String.fromCharCode(...bytes.subarray(i, i + 16384)));
    return btoa(chunks.join(''));
}

function isRasterImageType(type) {
    if (typeof type !== 'string') return false;
    const t = type.toLowerCase();
    return t.startsWith('image/') && t !== 'image/svg+xml';
}

function findClipboardImageFile(items, files) {
    const list = [...(items ?? [])];
    const pngItem = list.find(i => i.kind === 'file' && String(i.type ?? '').toLowerCase() === 'image/png');
    if (pngItem) return pngItem.getAsFile?.() ?? undefined;
    const otherItem = list.find(i => i.kind === 'file' && isRasterImageType(i.type));
    if (otherItem) return otherItem.getAsFile?.() ?? undefined;
    if (files?.length) {
        const fl = [...files];
        return fl.find(f => String(f.type ?? '').toLowerCase() === 'image/png') ?? fl.find(f => isRasterImageType(f.type));
    }
    return undefined;
}

// Decodes a non-PNG raster image blob (JPEG, WebP, GIF, AVIF, BMP, etc.) via `createImageBitmap`
// and re-encodes it as PNG bytes within `MAX_IMAGE_PIXELS` and `maxBytes` (#2572).
async function transcodeImageToPng(win, doc, blob, maxBytes) {
    const createBitmap = win?.createImageBitmap ?? globalThis.createImageBitmap;
    if (typeof createBitmap !== 'function') return undefined;
    let bitmap;
    try {
        bitmap = await createBitmap(blob);
    } catch {
        return undefined;
    }
    try {
        const w = bitmap.width | 0, h = bitmap.height | 0;
        if (w <= 0 || h <= 0 || w * h > MAX_IMAGE_PIXELS) return undefined;
        let canvas, ctx;
        const Offscreen = win?.OffscreenCanvas ?? globalThis.OffscreenCanvas;
        if (typeof Offscreen === 'function') {
            canvas = new Offscreen(w, h);
            ctx = canvas.getContext('2d');
        } else if (typeof doc?.createElement === 'function') {
            canvas = doc.createElement('canvas');
            canvas.width = w;
            canvas.height = h;
            ctx = canvas.getContext('2d');
        }
        if (!ctx) return undefined;
        ctx.drawImage(bitmap, 0, 0);
        if (typeof canvas.convertToBlob === 'function') {
            const out = await canvas.convertToBlob({ type: 'image/png' });
            return out && out.size > 0 && out.size <= maxBytes ? new Uint8Array(await out.arrayBuffer()) : undefined;
        }
        if (typeof canvas.toBlob === 'function') {
            const out = await new Promise(resolve => canvas.toBlob(resolve, 'image/png'));
            return out && out.size > 0 && out.size <= maxBytes ? new Uint8Array(await out.arrayBuffer()) : undefined;
        }
        return undefined;
    } catch {
        return undefined;
    } finally {
        bitmap.close?.();
    }
}

async function normalizeImageToPngBytes(win, doc, blob, maxBytes = MAX_IMAGE_BYTES) {
    if (!blob) return undefined;
    const type = String(blob.type ?? '').toLowerCase();
    if (!type || type === 'image/png') {
        return blob.size <= maxBytes ? new Uint8Array(await blob.arrayBuffer()) : undefined;
    }
    if (isRasterImageType(type)) return transcodeImageToPng(win, doc, blob, maxBytes);
    return undefined;
}

function captureControlSelection(el) {
    if (!el || typeof el.setSelectionRange !== 'function') return null;
    try {
        const start = el.selectionStart;
        const end = el.selectionEnd;
        if (typeof start !== 'number' || typeof end !== 'number') return null;
        return { start, end, dir: el.selectionDirection ?? 'none' };
    } catch {
        return null;
    }
}

function restoreControlSelection(el, saved) {
    if (!el || !saved || typeof el.setSelectionRange !== 'function') return;
    try {
        if (el.selectionStart === saved.start
            && el.selectionEnd === saved.end
            && (el.selectionDirection ?? 'none') === saved.dir) {
            return;
        }
        el.setSelectionRange(saved.start, saved.end, saved.dir);
    } catch {}
}

export function writeClipboardFallback(doc, text) {
    if (!doc || !doc.body || typeof doc.execCommand !== 'function') {
        throw new Error('Clipboard copy failed.');
    }
    const active = doc.activeElement ?? null;
    const savedControlSel = captureControlSelection(active);
    const selection = typeof doc.getSelection === 'function' ? doc.getSelection() : null;
    const ranges = [];
    if (selection) {
        for (let i = 0; i < selection.rangeCount; i++) {
            ranges.push(selection.getRangeAt(i).cloneRange());
        }
    }
    const field = doc.createElement('textarea');
    field.value = text;
    field.readOnly = true;
    field.tabIndex = -1;
    field.setAttribute('aria-hidden', 'true');
    field.setAttribute('data-rune-clipboard', '');
    field.style.cssText = 'position:fixed;left:-9999px;top:0;width:1px;height:1px;padding:0;border:0;opacity:0;pointer-events:none;font-size:16px;';
    doc.body.append(field);
    try {
        if (typeof field.focus === 'function') field.focus({ preventScroll: true });
        if (typeof field.select === 'function') field.select();
        if (typeof field.setSelectionRange === 'function') field.setSelectionRange(0, field.value.length);
        if (!doc.execCommand('copy')) {
            throw new Error('Clipboard copy failed.');
        }
    } finally {
        field.remove();
        const restoreSelection = () => {
            if (!selection) return;
            try {
                selection.removeAllRanges();
                for (const range of ranges) selection.addRange(range);
            } catch {}
        };
        const restoreFocus = () => {
            if (!active || typeof active.focus !== 'function') return;
            if ((active === doc.body || active === doc.documentElement) && doc.activeElement === active) return;
            try { active.focus({ preventScroll: true }); } catch {}
        };
        if (savedControlSel) {
            restoreSelection();
            restoreFocus();
            restoreControlSelection(active, savedControlSel);
        } else {
            restoreFocus();
            restoreSelection();
        }
    }
}

async function readClipboard(win, doc, board, forms) {
    if (forms === 'text' || !board.read) return { text: await board.readText() };
    const items = await board.read();
    const content = { text: '' };
    for (const item of items) {
        for (const [mime, key] of textForms) {
            if ((!content[key]) && item.types.includes(mime)) content[key] = await (await item.getType(mime)).text();
        }
        if (forms === 'all' && !content.png) {
            const imgType = item.types.includes('image/png') ? 'image/png' : item.types.find(isRasterImageType);
            if (imgType) {
                const bytes = await normalizeImageToPngBytes(win, doc, await item.getType(imgType), MAX_IMAGE_BYTES);
                if (bytes) content.png = base64(bytes);
            }
        }
    }
    return content;
}

async function writeClipboard(win, doc, board, content) {
    const hasRich = Boolean(content.html || content.rtf || content.png);
    const hasPlain = Boolean(content.text) || !hasRich;
    if (!board) {
        if (!hasPlain) throw new Error('The browser clipboard requires a secure context');
        writeClipboardFallback(doc, content.text ?? '');
        return;
    }
    if (hasRich) {
        if (board.write && win.ClipboardItem) {
            try {
                const formats = {};
                for (const [mime, key] of textForms) {
                    if (content[key] && (!win.ClipboardItem.supports || win.ClipboardItem.supports(mime)))
                        formats[mime] = new Blob([content[key]], { type: mime });
                }
                if (content.png) {
                    // Use Promise<Blob> so decoding/construction stays compatible with async ClipboardItem (#2328).
                    const pngPromise = Promise.resolve().then(() => {
                        const bytes = Uint8Array.from(atob(content.png), c => c.charCodeAt(0));
                        return new Blob([bytes], { type: 'image/png' });
                    });
                    formats['image/png'] = pngPromise;
                }
                if (!Object.keys(formats).length) throw new Error('This browser cannot write the requested clipboard format');
                try {
                    await board.write([new win.ClipboardItem(formats)]);
                    return;
                } catch (err) {
                    // Older browsers that don't accept Promise<Blob> in ClipboardItem fall back to a concrete Blob.
                    if (content.png && formats['image/png'] instanceof Promise) {
                        formats['image/png'] = await formats['image/png'];
                        await board.write([new win.ClipboardItem(formats)]);
                        return;
                    }
                    throw err;
                }
            } catch (error) {
                if (!hasPlain) throw error;
                const denied = error?.name === 'NotAllowedError' || error?.name === 'SecurityError';
                if (!denied && typeof board.writeText === 'function') {
                    try {
                        await board.writeText(content.text ?? '');
                        return;
                    } catch {}
                }
                writeClipboardFallback(doc, content.text ?? '');
                return;
            }
        }
        if (!hasPlain) throw new Error('This browser cannot write rich clipboard data');
    }
    if (typeof board.writeText === 'function') {
        try {
            await board.writeText(content.text ?? '');
            return;
        } catch {}
    }
    writeClipboardFallback(doc, content.text ?? '');
}

export function mountRuneClipboard(canvas, fields, send, take, signal, drop = {}) {
    const doc = canvas.ownerDocument;
    const win = doc.defaultView;
    let writingEvent = null;
    let readingEvent = null;
    let pending = null;

    function report(operation, error) {
        if (!signal.aborted) canvas.dispatchEvent(new win.CustomEvent('runeclipboarderror', {
            bubbles: true, detail: { operation, name: error.name, message: error.message }
        }));
    }

    async function perform(request) {
        const { operation, content, id } = request;
        let reply;
        let writeError = null;
        try {
            if (signal.aborted) return;
            if (operation === 'concealed') throw new Error('Browsers cannot own and expire a concealed clipboard item');
            if (operation === 'unsupported') throw new Error('No supported browser clipboard representation was supplied');
            if (operation === 'selection') {
                if (!writingEvent) return;
                for (const [mime, key] of textForms)
                    if (content[key] != null) writingEvent.data.setData(mime, content[key]);
                writingEvent.written = true;
                return;
            }
            if (operation === 'eventRead') {
                const event = readingEvent;
                if (!event) return;
                reply = event.content;
                const bytes = await normalizeImageToPngBytes(win, doc, event.image, MAX_IMAGE_BYTES);
                if (bytes) reply.png = base64(bytes);
                return;
            }
            const board = win.navigator.clipboard;
            if (operation === 'read') {
                // Check activation before even requesting permission. A timer cannot prompt for a read.
                if (!win.navigator.userActivation?.isActive || !doc.hasFocus())
                    throw new win.DOMException('This clipboard request requires a user gesture', 'NotAllowedError');
                if (!board) throw new Error('The browser clipboard requires a secure context');
                reply = await readClipboard(win, doc, board, request.forms);
            } else if (operation === 'write') {
                if (!win.navigator.userActivation?.isActive || !doc.hasFocus())
                    throw new win.DOMException('This clipboard request requires a user gesture', 'NotAllowedError');
                await writeClipboard(win, doc, board, content);
            }
        } catch (error) {
            writeError = error;
            report(operation, error);
        } finally {
            if ((operation === 'read' || operation === 'eventRead') && !signal.aborted) {
                send({ kind: 'clipboardReply', key: id, clipboard: reply });
            }
            // Copy acknowledgement event when request carries an ack id (#2744).
            if (operation === 'write' && id != null && !signal.aborted) {
                send({ kind: 'clipboardCopyAck', key: id, ok: !writeError, error: writeError?.message });
            }
        }
    }

    function drain() {
        const requests = take();
        if (!requests) return;
        for (const request of requests) {
            // Event DataTransfer access expires when its listener returns. Navigator writes
            // and reads instead run in transaction order so a read can see the preceding write.
            if (request.operation !== 'read' && request.operation !== 'write') {
                void perform(request);
                continue;
            }
            const result = pending ? pending.then(() => perform(request)) : perform(request);
            pending = result;
            void result.finally(() => { if (pending === result) pending = null; });
        }
    }

    function native(event) {
        if (!event.isTrusted || event.defaultPrevented) return;
        if (event.target?.hasAttribute?.('data-rune-clipboard')) return;
        const field = fields.clipboardTarget(event.target);
        if (event.target !== canvas && !field) return;
        if (field === 'password' && event.type !== 'paste') {
            event.preventDefault();
            return;
        }
        const data = event.clipboardData;
        if (!data) return;
        if (event.type === 'paste') {
            const files = field !== 'password' ? offerWebFiles(data.files) : [];
            const content = {
                text: data.getData('text/plain'),
                html: field !== 'password' && data.getData('text/html') || undefined,
                rtf: field !== 'password' && data.getData('text/rtf') || undefined,
                ...(files.length ? { files } : {})
            };
            const image = field !== 'password' ? findClipboardImageFile(data.items, data.files) : undefined;
            if (image && (String(image.type ?? '').toLowerCase() !== 'image/png' || image.size <= MAX_IMAGE_BYTES)) {
                readingEvent = { image, content };
                try {
                    if (send({ kind: 'clipboardPrepareImagePaste' })) {
                        event.preventDefault();
                        return;
                    }
                } finally {
                    readingEvent = null;
                    settleWebFiles(files);
                }
            }
            try {
                if (send({ kind: 'clipboardPaste', clipboard: content })) event.preventDefault();
            } finally {
                settleWebFiles(files);
            }
            return;
        }
        const cut = event.type === 'cut';
        const write = { data, written: false };
        writingEvent = write;
        try {
            if (!send({ kind: cut ? 'clipboardCut' : 'clipboardCopy' })) return;
            // Keep the native editor from deleting the selection if the clipboard write failed.
            event.preventDefault();
            if (cut) send({ kind: write.written ? 'clipboardCommitCut' : 'clipboardCancelCut' });
        } finally {
            writingEvent = null;
        }
    }

    // File drags route to hit-tested Rune drop targets first (bf28c3b5a); files dropped while a
    // Rune field has focus and no target claimed them forward as WebFile / image / text paste (#2157).
    async function pasteDroppedFiles(event, rawFiles) {
        const file = rawFiles[0];
        const editor = fields.activeEditor?.();
        if (!file || !editor) return;
        const isPassword = editor.type === 'password';
        const files = isPassword ? [] : offerWebFiles(rawFiles);
        if (!isPassword && isRasterImageType(file.type)) {
            readingEvent = { image: file, content: { text: '', ...(files.length ? { files } : {}) } };
            try {
                if (send({ kind: 'clipboardPrepareImagePaste' })) return;
            } finally {
                readingEvent = null;
                settleWebFiles(files);
            }
        }
        const isText = file.size <= MAX_DROP_TEXT && (file.type.startsWith('text/') || !file.type);
        let text = '';
        try { if (isText) text = await file.text(); } catch { text = ''; }
        if (!text && !files.length) return;
        try {
            send({ kind: 'clipboardPaste', clipboard: { text, ...(files.length ? { files } : {}) } });
        } finally {
            settleWebFiles(files);
        }
    }
    mountRuneDrop([canvas, ...(drop.surfaces ?? [])], {
        send,
        dropState: drop.dropState,
        point: drop.point,
        offer: offerWebFiles,
        settle: settleWebFiles,
        isSurface: drop.isSurface,
        fallbackEffect: () => (fields.activeEditor?.() ? 'copy' : 'none'),
        fallback: pasteDroppedFiles,
        signal,
    });

    for (const type of ['copy', 'cut', 'paste']) doc.addEventListener(type, native, { signal });
    return { drain };
}
