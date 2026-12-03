// Browser printing through a hidden `<iframe>` and `window.print()` (upstream 26e7915b1,
// `platform/web/platform.js`): a PDF via a blob URL, an HTML document via `srcdoc`, or
// rasterized RGBA pages wrapped in an HTML document with Rune's `@page` stylesheet.

function createHiddenPrintFrame() {
    if (typeof document === 'undefined' || !document.body) return null;
    const iframe = document.createElement('iframe');
    iframe.setAttribute('aria-hidden', 'true');
    iframe.setAttribute('data-rune-print', '1');
    iframe.style.cssText = 'position:fixed;right:0;bottom:0;width:0;height:0;border:0;visibility:hidden;pointer-events:none;';
    document.body.append(iframe);
    return iframe;
}

function triggerFramePrint(iframe, onCleanup) {
    let cleaned = false;
    const cleanup = () => {
        if (cleaned) return;
        cleaned = true;
        try { onCleanup?.(); } catch {}
        try { iframe.remove(); } catch {}
    };
    const trigger = () => {
        const win = iframe.contentWindow;
        if (!win || typeof win.print !== 'function') {
            cleanup();
            return;
        }
        try {
            if (typeof win.addEventListener === 'function') {
                win.addEventListener('afterprint', cleanup, { once: true });
            }
            win.focus?.();
            win.print();
        } catch {
            cleanup();
            return;
        }
        // Fallback cleanup if the browser omits afterprint on hidden iframes.
        if (typeof setTimeout === 'function') setTimeout(cleanup, 60_000);
    };
    return { trigger, cleanup };
}

export function printPdf(bytes, title) {
    const iframe = createHiddenPrintFrame();
    if (!iframe) return false;
    const blob = new Blob([bytes.slice()], { type: 'application/pdf' });
    const url = URL.createObjectURL(blob);
    const { trigger, cleanup } = triggerFramePrint(iframe, () => URL.revokeObjectURL(url));
    if (title) iframe.setAttribute('title', title);
    const onLoad = () => trigger();
    if (typeof iframe.addEventListener === 'function') {
        iframe.addEventListener('load', onLoad, { once: true });
        iframe.addEventListener('error', cleanup, { once: true });
    } else {
        iframe.onload = onLoad;
    }
    iframe.src = url;
    return true;
}

export function printHtml(html) {
    const iframe = createHiddenPrintFrame();
    if (!iframe) return false;
    const { trigger, cleanup } = triggerFramePrint(iframe);
    const onLoad = () => trigger();
    if (typeof iframe.addEventListener === 'function') {
        iframe.addEventListener('load', onLoad, { once: true });
        iframe.addEventListener('error', cleanup, { once: true });
    } else {
        iframe.onload = onLoad;
    }
    iframe.srcdoc = html;
    return true;
}

export function printRgbaPages(dims, buffers, css, title) {
    if (typeof document === 'undefined' || !document.body) return false;
    const pageCount = Math.min(Math.floor(dims.length / 2), buffers.length);
    if (pageCount <= 0) return false;
    const urls = [];
    for (let i = 0; i < pageCount; i++) {
        const w = dims[i * 2];
        const h = dims[i * 2 + 1];
        const rgba = buffers[i];
        const canvas = document.createElement('canvas');
        canvas.width = w;
        canvas.height = h;
        const ctx = typeof canvas.getContext === 'function' ? canvas.getContext('2d') : null;
        if (!ctx || typeof ctx.putImageData !== 'function') return false;
        const clamped = new Uint8ClampedArray(rgba.buffer, rgba.byteOffset, rgba.byteLength);
        const imageData = typeof ImageData === 'function'
            ? new ImageData(clamped, w, h)
            : { data: clamped, width: w, height: h };
        ctx.putImageData(imageData, 0, 0);
        urls.push(canvas.toDataURL('image/png'));
    }
    const pagesHtml = urls
        .map((src) => `<div class="rune-print-page"><img src="${src}" alt=""></div>`)
        .join('');
    const html = `<!doctype html><html><head><meta charset="utf-8"><title>${title}</title><style data-rune-print>${css}</style></head><body>${pagesHtml}</body></html>`;
    return printHtml(html);
}

function decodeBase64(text) {
    const raw = atob(String(text ?? ''));
    const out = new Uint8Array(raw.length);
    for (let i = 0; i < raw.length; i++) out[i] = raw.charCodeAt(i);
    return out;
}

/// Runs one print job drained from the Swift host (`rune_web_print`): `{ kind: 'pdf', pdf, title }`,
/// `{ kind: 'html', html }` or `{ kind: 'pages', pages: [{ width, height, rgba }], css, title }`
/// with base64 payloads. Returns whether the browser accepted it.
export function printRuneJob(job) {
    try {
        switch (job?.kind) {
        case 'pdf': return printPdf(decodeBase64(job.pdf), job.title ?? '');
        case 'html': return printHtml(String(job.html ?? ''));
        case 'pages': {
            const pages = Array.isArray(job.pages) ? job.pages : [];
            const dims = new Uint32Array(pages.length * 2);
            pages.forEach((page, i) => { dims[i * 2] = page.width >>> 0; dims[i * 2 + 1] = page.height >>> 0; });
            return printRgbaPages(dims, pages.map(page => decodeBase64(page.rgba)), String(job.css ?? ''), String(job.title ?? ''));
        }
        default: return false;
        }
    } catch {
        return false;
    }
}
