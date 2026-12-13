import { mountRuneDrop } from './rune-web-drop.mjs';
import { activeElementIn } from './rune-web-focus.mjs';
import { encodePngAsync, writeClipboardImage } from './rune-clipboard-image.mjs';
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
const handledPastes = new WeakSet();

function editableTarget(target) {
    let el = target?.nodeType === 3 ? target.parentElement : target;
    if (el?.tagName === 'INPUT' || el?.tagName === 'TEXTAREA' || el?._autoTextbox) return true;
    for (; el; el = el.parentElement) {
        if (el.isContentEditable) return true;
        const attr = el.getAttribute?.('contenteditable');
        if (attr != null) return attr.toLowerCase() !== 'false';
    }
    return false;
}
let nextWebFile = 1;

// Drop, paste and picker offers occupy one unsigned 32-bit namespace.
export function allocateWebFileID() {
    if (nextWebFile > 0xffffffff) throw new RangeError('Browser file ID space exhausted');
    return nextWebFile++;
}

export function offerWebFiles(files) {
    const out = [];
    for (const file of [...(files ?? [])].slice(0, MAX_WEB_FILES)) {
        const id = allocateWebFileID();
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
    if (!file || file.size > max || max < 0) return undefined;
    const bytes = new Uint8Array(await file.arrayBuffer());
    return bytes.byteLength <= max ? bytes : undefined;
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

function clipboardFiles(data) {
    const direct = Array.from(data.files ?? []).filter(Boolean);
    if (direct.length) return direct;
    // Safari sometimes supplies DataTransferItems without populating FileList.
    return Array.from(data.items ?? []).filter(item => item?.kind === 'file')
        .map(item => item.getAsFile?.()).filter(Boolean);
}

function findClipboardImageFile(files) {
    return files.find(file => file.type?.toLowerCase() === 'image/png')
        ?? files.find(file => isRasterImageType(file.type));
}

// Fit camera photos into a four-megapixel scratch canvas while preserving
// aspect ratio. A very narrow image still needs at least one row and column.
function fitTranscodeSize(width, height) {
    const max = 4_000_000;
    const scale = Math.min(1, Math.sqrt(max / (width * height)));
    const w = Math.min(max, Math.max(1, Math.floor(width * scale)));
    const h = Math.min(Math.floor(max / w), Math.max(1, Math.floor(height * scale)));
    return [w, h];
}

async function transcodeImageToPng(win, doc, blob, maxBytes) {
    const createBitmap = win?.createImageBitmap ?? globalThis.createImageBitmap;
    if (typeof createBitmap !== 'function') return undefined;
    let bitmap, canvas;
    try {
        bitmap = await createBitmap.call(win, blob);
        const {width, height} = bitmap;
        if (!Number.isSafeInteger(width) || !Number.isSafeInteger(height) ||
            width <= 0 || height <= 0 || width * height > MAX_IMAGE_PIXELS) return undefined;
        let [w, h] = fitTranscodeSize(width, height);
        const Offscreen = win?.OffscreenCanvas ?? globalThis.OffscreenCanvas;
        canvas = typeof Offscreen === 'function' ? new Offscreen(w, h) : doc?.createElement?.('canvas');
        if (!canvas) return undefined;
        for (let attempt = 0; attempt < 2; ++attempt) {
            if (canvas.width !== w) canvas.width = w;
            if (canvas.height !== h) canvas.height = h;
            const ctx = canvas.getContext('2d');
            if (!ctx) return undefined;
            ctx.drawImage(bitmap, 0, 0, w, h);
            if (canvas.convertToBlob || canvas.toBlob) {
                const out = canvas.convertToBlob
                    ? await canvas.convertToBlob({ type: 'image/png' })
                    : await new Promise(resolve => canvas.toBlob(resolve, 'image/png'));
                if (!out?.size) return undefined;
                if (out.size <= maxBytes) return new Uint8Array(await out.arrayBuffer());
            } else {
                const {data} = ctx.getImageData(0, 0, w, h);
                const bytes = new Uint8Array(data.buffer, data.byteOffset, data.byteLength);
                const result = await encodePngAsync(w, h, bytes, false, maxBytes);
                if (result.code !== 'too_large') return result.png;
            }
            if (w === 1 && h === 1) break;
            w = Math.max(1, Math.floor(w / 2));
            h = Math.max(1, Math.floor(h / 2));
        }
    } catch {
        return undefined;
    } finally {
        bitmap?.close?.();
        if (canvas) {
            try { canvas.width = 0; canvas.height = 0; } catch {}
        }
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

export function mountRuneClipboard(canvas, fields, send, take, signal, host = {}) {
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
        let writeCode;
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
                event.reading = true;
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
            } else if (operation === 'writeImage') {
                if (!win.navigator.userActivation?.isActive || !doc.hasFocus())
                    throw new win.DOMException('This clipboard request requires a user gesture', 'NotAllowedError');
                if (content?.png) {
                    await writeClipboard(win, doc, board, content);
                    return;
                }
                const extract = raw => host.clipboardImage?.(id, raw ? 1 : 2);
                const check = code => {
                    if (code) { writeCode = code; return false; }
                    if (!host.clipboardImage?.(id, 0)) { writeCode = 'superseded'; return false; }
                    return true;
                };
                await writeClipboardImage(extract, check, MAX_IMAGE_BYTES, win, signal);
            } else if (operation === 'write') {
                if (!win.navigator.userActivation?.isActive || !doc.hasFocus())
                    throw new win.DOMException('This clipboard request requires a user gesture', 'NotAllowedError');
                await writeClipboard(win, doc, board, content);
            }
        } catch (error) {
            writeError = error;
            report(operation, error);
        } finally {
            if (operation === 'read' || operation === 'eventRead') {
                try {
                    if (!signal.aborted) send({ kind: 'clipboardReply', key: id, clipboard: reply });
                } finally {
                    if (operation === 'eventRead') settleWebFiles(reply?.files);
                }
            }
            // Copy acknowledgement event when request carries an ack id (#2744).
            if (id != null && !signal.aborted &&
                ['write', 'writeImage', 'unsupported', 'concealed'].includes(operation)) {
                send({ kind: 'clipboardCopyAck', key: id, ok: !writeError, error: writeCode || writeError?.message });
            }
        }
    }

    function drain() {
        const requests = take();
        if (!requests) return;
        for (const request of requests) {
            // Event DataTransfer access expires when its listener returns. Navigator writes
            // and reads instead run in transaction order so a read can see the preceding write.
            if (request.operation !== 'read' && request.operation !== 'write' && request.operation !== 'writeImage') {
                void perform(request);
                continue;
            }
            // The deferred image data can outlive the gesture. Reserve the
            // write immediately and keep later reads behind its completion.
            const result = !pending ? perform(request)
                : request.operation === 'writeImage' ? Promise.all([pending, perform(request)])
                : pending.then(() => perform(request));
            pending = result;
            void result.finally(() => { if (pending === result) pending = null; });
        }
    }

    // With a mirrored selection the browser can paste into its DOM container
    // instead of the hidden app editor. Never claim another island's selection.
    function ownsAppPaste(target) {
        const active = activeElementIn(canvas);
        if (editableTarget(target) || (active !== fields.activeEditor() && editableTarget(active))) return false;
        const inMirror = node => node?.nodeType && host.surfaces?.some(root => root.contains(node));
        if (inMirror(target)) return true;
        const documentTarget = node => node === doc || node === doc.body || node === doc.documentElement;
        if (!documentTarget(target) && !host.isSurface?.(target) && target !== canvas) return false;
        return active === fields.activeEditor() || active === canvas || inMirror(active)
            || (host.allowDocumentPaste && (!active || documentTarget(active)));
    }

    function native(event) {
        if (signal.aborted || !event.isTrusted || event.defaultPrevented || handledPastes.has(event)) return;
        const target = event.composedPath?.()[0] ?? event.target;
        if (target?.hasAttribute?.('data-rune-clipboard')) return;
        const field = fields.clipboardTarget(target);
        if (!field) {
            if (event.type === 'paste' && fields.appImeActive?.()) {
                if (!ownsAppPaste(target)) return;
            } else if (target !== canvas) return;
        }
        if (field === 'password' && event.type !== 'paste') {
            event.preventDefault();
            return;
        }
        const data = event.clipboardData;
        if (!data) return;
        if (event.type === 'paste') {
            handledPastes.add(event);
            if (host.suppressPaste?.()) {
                event.preventDefault();
                return;
            }
            const rawFiles = field !== 'password' ? clipboardFiles(data) : [];
            const files = offerWebFiles(rawFiles);
            const content = {
                text: data.getData('text/plain'),
                html: field !== 'password' && data.getData('text/html') || undefined,
                rtf: field !== 'password' && data.getData('text/rtf') || undefined,
                ...(files.length ? { files } : {})
            };
            const image = findClipboardImageFile(rawFiles);
            if (image && (String(image.type ?? '').toLowerCase() !== 'image/png' || image.size <= MAX_IMAGE_BYTES)) {
                readingEvent = { image, content };
                try {
                    if (send({ kind: 'clipboardPrepareImagePaste' })) {
                        if (!readingEvent.reading) settleWebFiles(files);
                        event.preventDefault();
                        return;
                    }
                } catch (error) {
                    settleWebFiles(files);
                    throw error;
                } finally {
                    readingEvent = null;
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
                if (send({ kind: 'clipboardPrepareImagePaste' })) {
                    if (!readingEvent.reading) settleWebFiles(files);
                    return;
                }
            } catch (error) {
                settleWebFiles(files);
                throw error;
            } finally {
                readingEvent = null;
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
    mountRuneDrop([canvas, ...(host.surfaces ?? [])], {
        send,
        dropState: host.dropState,
        point: host.point,
        offer: offerWebFiles,
        settle: settleWebFiles,
        isSurface: host.isSurface,
        fallbackEffect: () => (fields.activeEditor?.() ? 'copy' : 'none'),
        fallback: pasteDroppedFiles,
        signal,
    });

    for (const surface of host.surfaces ?? []) surface.addEventListener('paste', native, { signal });
    for (const type of ['copy', 'cut', 'paste']) doc.addEventListener(type, native, { signal });
    return { drain };
}
