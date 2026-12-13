// Native document elements mirror the drawn text and geometry. The browser owns selection,
// fragment navigation, and horizontal momentum scrolling inside the document.
const tags = new Map(Object.entries({
    main: 'main', navigation: 'nav', banner: 'header', contentinfo: 'footer',
    region: 'section', article: 'article', complementary: 'aside', list: 'ul', listitem: 'li',
    'description-list': 'dl', term: 'dt', definition: 'dd',
    figure: 'figure', text: 'p', paragraph: 'p', link: 'a', button: 'button'
}));

const GENERIC_FAMILIES = new Set([
    'serif', 'sans-serif', 'monospace', 'cursive', 'fantasy', 'system-ui',
    'ui-serif', 'ui-sans-serif', 'ui-monospace', 'ui-rounded', 'emoji', 'math', 'fangsong'
]);

// Matches Rust's `open_url::check_href` (#1548): allows http:, https:, mailto:, or a relative
// path/query/fragment that isn't scheme-relative (`//`). Rejects whitespace, control chars,
// invalid percent escapes, %00, and unsafe schemes (javascript:, data:, file:, etc.).
export function safeHref(url) {
    if (typeof url !== 'string') return null;
    const s = url.trim();
    if (!s || s.length > 8192 || /[\s\u0000-\u001f\u007f-\u009f\\"<>^`{|}]/.test(s)) return null;
    if (/%(?![0-9a-fA-F]{2})|%00/.test(s)) return null;
    const delim = s.search(/[:/?#]/);
    if (!s.startsWith('//') && (delim === -1 || s[delim] !== ':')) return s;
    const colon = s.indexOf(':');
    if (colon <= 0) return null;
    const scheme = s.slice(0, colon).toLowerCase();
    const rest = s.slice(colon + 1);
    if (scheme === 'http' || scheme === 'https') {
        if (!rest.startsWith('//')) return null;
        const after = rest.slice(2);
        const end = after.search(/[/?#]/);
        const auth = end === -1 ? after : after.slice(0, end);
        const tail = end === -1 ? '' : after.slice(end);
        if (!auth || /[\[\]]/.test(tail)) return null;
        const at = auth.lastIndexOf('@');
        const hp = at === -1 ? auth : auth.slice(at + 1);
        if (at !== -1 && (!auth.slice(0, at) || /[\[\]@]/.test(auth.slice(0, at)))) return null;
        if (!hp || hp.startsWith('.') || hp.includes('..')) return null;
        return `${scheme}:${rest}`;
    }
    if (scheme === 'mailto') {
        if (!rest || rest.startsWith('//') || /[\[\]]/.test(rest)) return null;
        return `${scheme}:${rest}`;
    }
    return null;
}

// Escapes named font families so authored font names cannot break out of CSS declarations (#1548).
export function sanitizeFontFamily(family) {
    if (typeof family !== 'string' || !family.trim()) return 'sans-serif';
    const parts = [];
    for (const raw of family.split(',')) {
        const trimmed = raw.trim();
        if (!trimmed) continue;
        if (/^var\(--[a-zA-Z0-9_-]+(?:,[a-zA-Z0-9\s-]+)?\)$/.test(trimmed)) {
            parts.push(trimmed);
            continue;
        }
        const unquoted = trimmed.replace(/^["']|["']$/g, '').trim();
        const lower = unquoted.toLowerCase();
        if (GENERIC_FAMILIES.has(lower)) {
            parts.push(lower);
            continue;
        }
        const clean = unquoted.replace(/[\u0000-\u001f\u007f-\u009f"'\\;{}<>]/g, '').trim();
        if (clean) parts.push(`"${clean}"`);
    }
    return parts.length ? parts.join(', ') : 'sans-serif';
}

// CSSOM `CSS.escape` fallback for `#id` selectors, supporting HTML5 numeric-leading IDs (#2661).
export function cssEscape(value) {
    const s = String(value);
    if (typeof globalThis.CSS?.escape === 'function') return globalThis.CSS.escape(s);
    let out = '';
    for (let i = 0; i < s.length; i++) {
        const code = s.charCodeAt(i);
        if (code === 0) { out += '\uFFFD'; continue; }
        if (
            (code >= 0x0001 && code <= 0x001f)
            || code === 0x007f
            || (i === 0 && code >= 0x0030 && code <= 0x0039)
            || (i === 1 && code >= 0x0030 && code <= 0x0039 && s.charCodeAt(0) === 0x002d)
        ) {
            out += `\\${code.toString(16)} `;
            continue;
        }
        if (i === 0 && s.length === 1 && code === 0x002d) { out += '\\-'; continue; }
        if (
            code >= 0x0080
            || code === 0x002d || code === 0x005f
            || (code >= 0x0030 && code <= 0x0039)
            || (code >= 0x0041 && code <= 0x005a)
            || (code >= 0x0061 && code <= 0x007a)
        ) {
            out += s.charAt(i);
        } else {
            out += `\\${s.charAt(i)}`;
        }
    }
    return out;
}

export function isDocumentText(node) {
    return node.role === 'text' || node.role === 'paragraph';
}

export function documentTag(node) {
    if (Number.isInteger(node.inlineStart) && Number.isInteger(node.inlineEnd)) return 'a';
    if (node.role === 'heading') return 'h' + Math.max(1, Math.min(6, Math.trunc(node.level) || 2));
    if (node.role === 'list' && (node.ordered || node.listStart != null || node.tag === 'ol')) return 'ol';
    return tags.get(node.role) ?? 'div';
}

export function installDocumentSelectionStyle(root) {
    if (root.hasAttribute('data-rune-document-mirror')) return;
    root.setAttribute('data-rune-document-mirror', '');
    root.style.opacity = '1';
    root.style.color = 'transparent';
    const style = root.ownerDocument.createElement('style');
    style.textContent = `
        [data-rune-document-mirror] { forced-color-adjust:none }
        [data-rune-document-mirror] :where(a,button,input,textarea) {
            background:transparent; color:transparent; -webkit-tap-highlight-color:transparent
        }
        [data-rune-document-mirror] :where(input,textarea):not(:focus) { caret-color:transparent }
        [data-rune-document-mirror] :where(ul,ol,li) { list-style:none }
        [data-rune-document-mirror] :focus-visible {
            outline:2px solid var(--rune-focus,Highlight); outline-offset:2px; border-radius:4px
        }
        [data-rune-document-mirror] ::selection {
            background:var(--rune-selection,rgba(80,150,255,.35)); color:transparent
        }
        [data-rune-document-mirror] [data-rune-scroll-x]::-webkit-scrollbar { display:none }
    `;
    root.append(style);
}

function setFont(box, font) {
    const style = box.style;
    style.fontFamily = sanitizeFontFamily(font?.family);
    style.fontSize = (font?.size ?? 14) + 'px';
    style.fontWeight = font?.weight ?? 'normal';
    style.fontStyle = font?.italic ? 'italic' : 'normal';
    style.lineHeight = font ? font.lineHeight + 'px' : '1.25';
    style.letterSpacing = font ? font.tracking + 'px' : 'normal';
    style.textAlign = font?.align ?? 'start';
    style.textTransform = font?.textTransform === 'uppercase' || font?.textTransform === 'lowercase'
        ? font.textTransform : '';
    style.whiteSpace = 'pre-wrap';
    style.overflowWrap = 'break-word';
}

// Detects how this browser represents `Element.scrollLeft` on a `direction: rtl` container:
// - 'negative': 0 at the right (start) edge, -(scrollWidth - clientWidth) at the left (end) edge
//   (CSSOM View standard: Chromium >= 85, Firefox, Safari >= 15.4).
// - 'reverse':  0 at the right (start) edge, +(scrollWidth - clientWidth) at the left (end) edge
//   (legacy Edge / IE).
// - 'default':  +(scrollWidth - clientWidth) at the right (start) edge, 0 at the left (end) edge
//   (legacy Blink / WebKit).
let rtlScrollType = null;
export function detectRtlScrollType(doc = globalThis.document) {
    if (rtlScrollType) return rtlScrollType;
    const host = doc?.body ?? doc?.documentElement;
    if (!host) return 'negative';
    const outer = doc.createElement('div');
    outer.dir = 'rtl';
    outer.style.cssText = 'position:fixed;top:-9999px;left:-9999px;width:40px;height:40px;overflow-x:scroll;overflow-y:hidden;scrollbar-width:none;visibility:hidden;pointer-events:none;';
    const inner = doc.createElement('div');
    inner.style.cssText = 'width:80px;height:1px;';
    outer.append(inner);
    host.append(outer);
    let type = 'negative';
    if (outer.scrollWidth > outer.clientWidth) {
        if (outer.scrollLeft > 0) {
            type = 'default';
        } else {
            outer.scrollLeft = 1;
            type = outer.scrollLeft === 0 ? 'negative' : 'reverse';
        }
        rtlScrollType = type;
    }
    outer.remove();
    return type;
}

function isRtl(el) {
    if (el.dir === 'rtl') return true;
    if (el.dir === 'ltr') return false;
    return globalThis.getComputedStyle?.(el).direction === 'rtl';
}

// Normalizes `el.scrollLeft` into Rune's logical horizontal scroll offset (0 at the inline-start
// edge, growing toward the inline-end edge up to `scrollWidth - clientWidth`).
export function readScrollX(el) {
    const raw = el.scrollLeft;
    if (!Number.isFinite(raw)) return 0;
    const max = Math.max(0, el.scrollWidth - el.clientWidth);
    if (!isRtl(el)) return Math.min(Math.max(raw, 0), max);
    const type = detectRtlScrollType(el.ownerDocument);
    const logical = type === 'negative' ? -raw : type === 'default' ? max - raw : raw;
    return Math.min(Math.max(logical, 0), max);
}

// Converts Rune's logical horizontal scroll offset (`0..=max`) into the DOM `scrollLeft` value
// expected by `el`'s direction and browser RTL scroll model.
export function domScrollLeft(el, x) {
    if (!Number.isFinite(x)) return 0;
    const max = Math.max(0, el.scrollWidth - el.clientWidth);
    const clamped = Math.min(Math.max(x, 0), max);
    if (!isRtl(el)) return clamped;
    const type = detectRtlScrollType(el.ownerDocument);
    if (type === 'negative') return clamped === 0 ? 0 : -clamped;
    if (type === 'default') return max - clamped;
    return clamped;
}

// Mirrors a horizontal viewport's direction and logical offset from Rune into the DOM container.
export function applyScrollX(record, x, rtl) {
    const box = record?.box;
    if (!box) return;
    if (rtl !== undefined) {
        const dir = rtl ? 'rtl' : 'ltr';
        if (box.dir !== dir) box.dir = dir;
    }
    const target = domScrollLeft(box, x);
    if (Math.abs(box.scrollLeft - target) > 0.5) box.scrollLeft = target;
    if (record.pageScroll) {
        record.pageScroll.requested = Math.max(0, Number.isFinite(x) ? x : 0);
        record.pageScroll.pending = false;
        record.pageScroll.seen = readScrollX(box);
    }
}

function syncScroller(record, node, send) {
    const { box } = record;
    if (!Number.isFinite(node.pageContentWidth)) {
        if (record.pageScroll) {
            box.removeEventListener('scroll', record.pageScroll.listener);
            record.spacer.remove();
            record.spacer = null;
            record.pageScroll = null;
            box.removeAttribute('data-rune-scroll-x');
            box.style.removeProperty('scrollbar-width');
            box.style.removeProperty('touch-action');
        }
        return;
    }
    let scroll = record.pageScroll;
    if (!scroll) {
        const spacer = box.ownerDocument.createElement('span');
        spacer.style.cssText = 'position:absolute;inset-inline-start:0;top:0;height:1px;pointer-events:none';
        spacer.setAttribute('aria-hidden', 'true');
        box.append(spacer);
        record.spacer = spacer;
        scroll = { requested: undefined, pending: false, seen: 0 };
        scroll.listener = () => {
            const offset = readScrollX(box);
            if (Math.abs(offset - scroll.seen) <= 0.5) return;
            scroll.seen = offset;
            send({ kind: 'pageScrollX', key: node.path, x: offset });
        };
        box.setAttribute('data-rune-scroll-x', '');
        box.addEventListener('scroll', scroll.listener, { passive: true });
        record.pageScroll = scroll;
    }
    if (node.rtl !== undefined || node.dir !== undefined) {
        const dir = (node.rtl === true || node.dir === 'rtl') ? 'rtl' : 'ltr';
        if (box.dir !== dir) {
            box.dir = dir;
            scroll.pending = true;
        }
    }
    const width = Math.max(0, node.pageContentWidth) + 'px';
    if (record.spacer.style.width !== width) record.spacer.style.width = width;
    const requested = Math.max(0, node.pageScrollX ?? 0);
    if (scroll.requested !== requested) {
        scroll.requested = requested;
        scroll.pending = true;
    }
    box.style.overflowX = 'auto';
    box.style.overflowY = 'hidden';
    box.style.pointerEvents = 'auto';
    box.style.touchAction = 'pan-x pan-y pinch-zoom';
    box.style.scrollbarWidth = 'none';
}

// HTML5 allows any non-empty id without ASCII whitespace, including numeric-leading IDs (#2661).
function validHtmlId(value) {
    return typeof value === 'string' && value.length > 0 && !/[\t\n\f\r ]/.test(value);
}

export function applyDocumentNode(record, node, send) {
    const { box, control } = record;
    if (record.defaultID === undefined) record.defaultID = box.id;
    const id = validHtmlId(node.anchor) ? node.anchor : record.defaultID;
    if (box.id !== id) box.id = id;
    if (box.localName === 'main' || node.role === 'main') {
        if (validHtmlId(node.anchor)) {
            if (box.getAttribute('tabindex') !== '-1') box.tabIndex = -1;
        } else if (box.getAttribute('tabindex') === '-1') {
            box.removeAttribute('tabindex');
        }
    }
    if (box.localName === 'ol' && node.listStart != null) {
        const start = String(Math.trunc(node.listStart));
        if (box.getAttribute('start') !== start) box.setAttribute('start', start);
    } else if (box.hasAttribute('start')) {
        box.removeAttribute('start');
    }
    const text = isDocumentText(node) || node.role === 'heading';
    const link = box.localName === 'a';
    const button = box.localName === 'button';
    const inline = link && Number.isInteger(node.inlineStart) && Number.isInteger(node.inlineEnd);
    if (button) box.type = 'button';
    if (link) {
        // Internal link actions also have a Rune ID. Only safe navigable URLs get an href (#1548).
        const target = !node.states?.includes('disabled') ? safeHref(node.url) : null;
        // Older hosts also set url for opaque inline action IDs. Preserve
        // explicit relative hrefs, including bare file names, in new packets.
        const href = inline && !node.inlineHref && target && !/[./:?#]/.test(target) ? null : target;
        if (href) {
            if (box.getAttribute('href') !== href) box.setAttribute('href', href);
        } else {
            box.removeAttribute('href');
        }
        const isWebExternal = Boolean(href && /^(?:https?:\/\/|mailto:)/i.test(href));
        if (/#link-\d+$/.test(node.path) && isWebExternal) {
            box.target = '_blank';
            box.rel = 'noopener noreferrer';
        } else {
            box.removeAttribute('target');
            box.removeAttribute('rel');
        }
        // Inline link help mirrors as aria-description (#1739).
        const desc = node.description ?? node.help;
        if (desc) {
            if (box.getAttribute('aria-description') !== desc) box.setAttribute('aria-description', desc);
        } else if (box.hasAttribute('aria-description')) {
            box.removeAttribute('aria-description');
        }
        box.style.textDecoration = 'none';
    }
    if (inline) {
        // The parent carries the painted font and wraps this real text range in the anchor.
        box.style.position = 'static';
        box.style.font = 'inherit';
        box.style.letterSpacing = 'inherit';
        box.style.whiteSpace = 'inherit';
    } else if (text || link || button) {
        box.style.position = 'absolute';
        setFont(box, node.font);
    }
    box.style.pointerEvents = node.selectable || (link && !node.states?.includes('disabled')) ? 'auto' : 'none';
    if (text || link || button) {
        box.style.userSelect = box.style.webkitUserSelect = inline ? 'inherit' : node.selectable ? 'text' : 'none';
        box.style.cursor = link && !node.states?.includes('disabled') ? 'pointer' : node.selectable ? 'text' : '';
    }
    if (isDocumentText(node)) {
        if (node.documentText != null && node.name && node.documentText !== node.name) {
            if (box.getAttribute('aria-label') !== node.name) box.setAttribute('aria-label', node.name);
        } else box.removeAttribute('aria-label');
    }
    if (control !== box) control.style.background = 'transparent';
    syncScroller(record, node, send);
}

// Keep the text and anchor nodes for untouched ranges. Replacing innerHTML would collapse
// a browser selection on each geometry update, even when the text itself did not change.
function layoutInlineLinks(record, slots, content) {
    if (!record.children.length && !record.inlineFlow) return false;
    const links = record.children.map(path => slots.get(path)).filter(child => child?.box.localName === 'a' &&
        Number.isInteger(child.node.inlineStart) && Number.isInteger(child.node.inlineEnd));
    if (!links.length) {
        if (record.inlineFlow) {
            for (const gap of record.inlineFlow) gap.remove();
            record.inlineFlow = null;
        }
        return false;
    }
    links.sort((a, b) => a.node.inlineStart - b.node.inlineStart);
    const gaps = record.inlineFlow ??= [];
    const { box } = record;
    let cursor = box.firstChild;
    function place(element) {
        if (element !== cursor) box.insertBefore(element, cursor);
        cursor = element.nextSibling;
    }
    function putText(element, words) {
        if (element.data !== words) element.data = words;
        place(element);
    }
    const leading = record.text ?? (record.documentText ??= box.ownerDocument.createTextNode(''));
    let end = 0;
    for (let i = 0; i < links.length; i++) {
        const link = links[i];
        const start = Math.max(end, Math.min(content.length, link.node.inlineStart));
        const stop = Math.max(start, Math.min(content.length, link.node.inlineEnd));
        putText(i ? gaps[i - 1] : leading, content.slice(end, start));
        const words = content.slice(start, stop);
        if (!link.documentText) {
            link.documentText = box.ownerDocument.createTextNode(words);
            link.box.append(link.documentText);
        } else if (link.documentText.data !== words) link.documentText.data = words;
        place(link.box);
        gaps[i] ??= box.ownerDocument.createTextNode('');
        end = stop;
    }
    putText(gaps[links.length - 1], content.slice(end));
    while (gaps.length > links.length) gaps.pop().remove();
    return true;
}

export function finishDocumentNode(record, slots) {
    const { box, node, pageScroll } = record;
    if (pageScroll?.pending) {
        pageScroll.pending = false;
        const target = domScrollLeft(box, pageScroll.requested);
        if (Math.abs(box.scrollLeft - target) > 0.5) box.scrollLeft = target;
        // The browser can clamp this offset at the end, and delivers its scroll event later.
        pageScroll.seen = readScrollX(box);
    }
    const content = node.documentText ?? node.name ?? '';
    if ((node.role === 'heading' || isDocumentText(node)) && layoutInlineLinks(record, slots, content)) return;
    if (isDocumentText(node)) {
        if (record.text.data !== content) record.text.data = content;
        return;
    }
    if (node.role !== 'heading' && node.role !== 'link' && node.role !== 'button') return;
    if (box.localName === 'a' && Number.isInteger(node.inlineStart)) return;
    // A heading wrapping a drawn text node already gets that child's contents (including its
    // selection). Label-only nodes need a text node for native Find, copying and narration.
    const hasContents = record.children.some(path => !path.startsWith(node.path + '#link-'));
    const label = !hasContents ? content : null;
    if (label) {
        if (!record.documentText) {
            record.documentText = box.ownerDocument.createTextNode(label);
            box.append(record.documentText);
        } else if (record.documentText.data !== label) record.documentText.data = label;
    } else if (record.documentText) {
        record.documentText.remove();
        record.documentText = null;
    }
}
