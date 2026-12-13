import { cssEscape } from './rune-web-document-nodes.mjs';

const AUTO_HEIGHT = new Set(['auto', 'initial', 'unset', 'revert', 'revert-layer']);

// Styles an inline `App::canvas_id` canvas to fill its parent's width while preserving any height
// the page gave it. When `fitHeight` is false and CSS left height unset, falls back to `specHeight` (#2556).
function applyInlineHeightFallback(canvas, specHeight, fitHeight, win) {
    if (fitHeight || !Number.isFinite(specHeight) || specHeight <= 0) return;
    const style = canvas.style;
    const inlineH = String(style.getPropertyValue?.('height') ?? style.height ?? '').trim().toLowerCase();
    if (inlineH && !AUTO_HEIGHT.has(inlineH)) return;
    const before = typeof canvas.getBoundingClientRect === 'function' ? canvas.getBoundingClientRect().height : 0;
    if (before > 0) {
        const origW = canvas.getAttribute('width');
        const origH = canvas.getAttribute('height');
        let tracksIntrinsic = false;
        try {
            canvas.setAttribute('width', '100');
            canvas.setAttribute('height', '1');
            if (Math.abs(canvas.getBoundingClientRect().height - before) > 0.5) {
                tracksIntrinsic = true;
            } else {
                canvas.setAttribute('width', '1');
                canvas.setAttribute('height', '100');
                if (Math.abs(canvas.getBoundingClientRect().height - before) > 0.5) {
                    tracksIntrinsic = true;
                }
            }
        } finally {
            if (origW === null) canvas.removeAttribute('width');
            else canvas.setAttribute('width', origW);
            if (origH === null) canvas.removeAttribute('height');
            else canvas.setAttribute('height', origH);
        }
        if (tracksIntrinsic) style.setProperty('height', `${specHeight}px`);
        return;
    }
    const cs = win?.getComputedStyle?.(canvas);
    const cssHeight = String(cs?.height ?? '').trim().toLowerCase();
    const cssAspect = String(cs?.aspectRatio ?? '').trim().toLowerCase();
    if ((!cssHeight || AUTO_HEIGHT.has(cssHeight)) && (!cssAspect || cssAspect === 'auto')) {
        style.setProperty('height', `${specHeight}px`);
    }
}

// Mount the surface into the article or full-window canvas requested by Swift.
export function selectRuneCanvas(provided, config) {
    let canvas = provided, owned = false;
    const id = typeof canvas === 'string' ? canvas : !canvas && config.canvasId;
    if (id) {
        canvas = document.getElementById(id);
        if (!(canvas instanceof HTMLCanvasElement)) throw Error('Missing Rune canvas #' + id);
    } else if (!canvas) {
        canvas = document.createElement('canvas');
        document.body.append(canvas);
        owned = true;
    }
    const doc = canvas.ownerDocument, win = doc.defaultView;
    const hadCanvasAttr = canvas.hasAttribute('data-rune-canvas');
    // Mark the app canvas with data-rune-canvas (#2427).
    if (!hadCanvasAttr) canvas.setAttribute('data-rune-canvas', '');
    let wrapper, probe, staticHandoff;
    const changes = [];
    function style(node, values) {
        for (const [name, value] of Object.entries(values)) {
            const previous = node.style.getPropertyValue(name), priority = node.style.getPropertyPriority(name);
            node.style.setProperty(name, value);
            changes.push(() => {
                if (node.style.getPropertyValue(name) === value) node.style.setProperty(name, previous, priority);
            });
        }
    }
    let page, viewport;
    let savedTitle;
    let requestedHeight;
    const originalHeight = [canvas.style.height, canvas.style.getPropertyPriority('height')];
    const full = !config.webDocument && (owned || (config.fullViewport && !config.fitContentHeight));
    if (config.webDocument) {
        style(doc.body, {margin:'0px'});
        wrapper = doc.createElement('div');
        wrapper.dataset.runeBand = '';
        const staticPage = doc.querySelector('[data-rune-static]:not(style)');
        wrapper.style.cssText = (staticPage ? 'position:absolute;inset:0 0 auto;' : 'position:relative;') +
            'width:100%;height:0;overflow:clip;overflow-anchor:none;';
        canvas.replaceWith(wrapper);
        wrapper.append(canvas);
        style(canvas, {position:'absolute', left:'0px', top:'0px', width:'100%', display:'block',
            'touch-action':'pan-x pan-y pinch-zoom', 'transform-origin':'top left'});
        const oldHeight = canvas.style.height, oldTransform = canvas.style.transform;
        changes.push(() => { canvas.style.height = oldHeight; canvas.style.transform = oldTransform; });
        probe = doc.createElement('div');
        probe.style.cssText = 'position:fixed;visibility:hidden;pointer-events:none;height:100lvh;width:0;';
        wrapper.append(probe);
        if (staticPage) staticHandoff = handOffStatic(doc, win, wrapper, staticPage, canvas);
        let offset = 0, height = 0;
        page = {
            container: wrapper,
            focused: false,
            presented() {
                staticHandoff?.presented();
            },
            measure(limit) {
                const dpr = Math.max(0.5, win.devicePixelRatio || 1);
                const view = probe.offsetHeight || win.innerHeight;
                const band = Math.min(view + 512, limit / dpr);
                const width = Math.min(wrapper.clientWidth || doc.documentElement.clientWidth, limit / dpr);
                if (canvas.style.height !== band + 'px') canvas.style.height = band + 'px';
                return [width, band, dpr, Math.min(view, band)];
            },
            scrollY() {
                // An embedded article can have content before it in the native document.
                const docTop = wrapper.getBoundingClientRect().top + win.scrollY;
                return win.scrollY - docTop;
            },
            sync(natural, top, focus) {
                this.focused = Boolean(focus);
                if (natural !== height) { height = natural; wrapper.style.height = Math.ceil(height) + 'px'; }
                if (offset !== top) { offset = top; canvas.style.transform = 'translate3d(0,' + top + 'px,0)'; }
            }
        };
    } else if (full) {
        // Keep full-window canvas at layout viewport (`inset: 0; width: 100%; height: 100%`) so
        // visualViewport shrink on mobile software keyboards does not squash or steal text focus (#2301).
        style(canvas, {position:'fixed', inset:'0px', width:'100%', height:'100%', display:'block', 'touch-action':'none'});
        if (!config.clickThroughEmpty) style(doc.body, {margin:'0px', overflow:'hidden', 'overscroll-behavior':'none'});
        viewport = fullWindowViewport(canvas, doc, win);
        const preview = doc.querySelector?.('[data-rune-static]:not(style)');
        if (preview) staticHandoff = handOffStatic(doc, win, null, preview, canvas);
    } else if (config.canvasId) {
        style(canvas, {width:'100%', display:'block', 'touch-action':config.fitContentHeight ? 'pan-y pinch-zoom' : 'none',
            outline:'none', 'user-select':'none', '-webkit-user-select':'none'});
        applyInlineHeightFallback(canvas, config.specHeight ?? config.height, Boolean(config.fitContentHeight), win);
        if (canvas.style.height !== originalHeight[0]) {
            const applied = canvas.style.height;
            changes.push(() => {
                if (canvas.style.height === applied) canvas.style.setProperty('height', ...originalHeight);
            });
        }
    }
    if (page || (full && !config.clickThroughEmpty)) savedTitle = doc.title;
    // Restore borrowed styles before notifying the page of a fatal GPU
    // failure. Disposal must leave edits made by the fallback listener alone.
    function restoreStyles() {
        if (requestedHeight !== undefined && canvas.style.height === requestedHeight) {
            canvas.style.setProperty('height', ...originalHeight);
        }
        requestedHeight = undefined;
        if (savedTitle !== undefined) doc.title = savedTitle;
        savedTitle = undefined;
        staticHandoff?.dispose();
        staticHandoff = null;
        for (const undo of changes.splice(0).reverse()) undo();
    }
    return {canvas, page, full, viewport, restoreStyles, presented(root) { staticHandoff?.presented(root); }, get hasRequestedHeight() { return requestedHeight !== undefined; },
    setHeight(height) {
        if (page || !Number.isFinite(height) || height <= 0) return false;
        const value = height + 'px';
        if (canvas.style.height === value) return false;
        canvas.style.height = value;
        requestedHeight = canvas.style.height;
        return true;
    }, setTitle(title) {
        if (savedTitle !== undefined) doc.title = title;
    }, dispose() {
        viewport?.dispose();
        restoreStyles();
        if (wrapper?.contains(canvas)) wrapper.replaceWith(canvas);
        else wrapper?.remove();
        if (!hadCanvasAttr) canvas.removeAttribute('data-rune-canvas');
        if (owned) canvas.remove();
    }};
}

// Tracks safe-area insets and unzoomed visualViewport band without resizing the full-window
// layout-viewport canvas when mobile soft keyboards open (#1539, #2301).
function fullWindowViewport(canvas, doc, win) {
    const probe = doc.createElement('div');
    probe.style.cssText = 'position:fixed;visibility:hidden;pointer-events:none;width:0;height:0;height:100lvh;box-sizing:content-box;' +
        'padding:env(safe-area-inset-top) env(safe-area-inset-right) env(safe-area-inset-bottom) env(safe-area-inset-left)';
    doc.body.append(probe);
    let observer, visualFrame = null, disposed = false;
    function cancelVisual() {
        if (visualFrame !== null) win.cancelAnimationFrame?.(visualFrame);
        visualFrame = null;
    }
    return {
        insets: [0, 0, 0, 0],
        visual: null,
        largeHeight: 0,
        watch(resized, options, onVisualViewport) {
            const readVisual = () => {
                const layoutH = Number.isFinite(win.innerHeight) && win.innerHeight > 0 ? win.innerHeight : 0;
                const v = win.visualViewport;
                if (!v || layoutH <= 0) return null;
                const scale = Number.isFinite(v.scale) && v.scale > 0 ? v.scale : 1;
                const top = typeof v.offsetTop === 'number' && Number.isFinite(v.offsetTop) ? Math.max(0, v.offsetTop) : 0;
                const vh = typeof v.height === 'number' && Number.isFinite(v.height) && v.height > 0 ? v.height : layoutH;
                // Preserve unclamped height through iOS bottom rubber-band overscroll.
                if (scale > 1.01) return [top, top + vh, layoutH, scale];
                const bottom = Math.min(layoutH, top + vh);
                return bottom > top ? [top, bottom, layoutH] : null;
            };
            let width, orientation;
            const update = (layout = true) => {
                if (disposed || options?.signal?.aborted) return;
                cancelVisual();
                const rotation = win.screen?.orientation;
                const current = rotation?.type || (rotation?.angle ?? win.orientation);
                let largeHeight = this.largeHeight;
                // Safari can emit both scroll and resize for every keyboard animation frame.
                // Read CSS only after a layout change, a rotation, or a probe resize.
                if (layout || width !== win.innerWidth || orientation !== current) {
                    width = win.innerWidth;
                    orientation = current;
                    const css = win.getComputedStyle(probe);
                    const insets = [css.paddingTop, css.paddingRight, css.paddingBottom, css.paddingLeft]
                        .map(value => parseFloat(value) || 0);
                    if (insets.some((n, i) => n !== this.insets[i])) this.insets = insets;
                    largeHeight = parseFloat(css.height) || 0;
                }
                const nextVisual = readVisual();
                const visualChanged = (nextVisual === null) !== (this.visual === null) ||
                    (nextVisual && this.visual && (nextVisual.length !== this.visual.length ||
                        nextVisual.some((n, i) => i === 3 ? n !== this.visual[i] : Math.abs(n - this.visual[i]) > 0.5)));
                if (visualChanged || this.largeHeight !== largeHeight) {
                    this.visual = nextVisual;
                    this.largeHeight = largeHeight;
                    onVisualViewport?.(nextVisual, largeHeight);
                }
                // visualViewport-only keyboard resize must not steal layout viewport size or drop focus.
                if (layout && !disposed) resized();
            };
            const visualUpdate = () => {
                if (disposed || visualFrame !== null) return;
                if (!win.requestAnimationFrame) return update(false);
                visualFrame = win.requestAnimationFrame(() => {
                    visualFrame = null;
                    update(false);
                });
            };
            options?.signal?.addEventListener('abort', cancelVisual, { once: true });
            win.visualViewport?.addEventListener('resize', visualUpdate, options);
            win.visualViewport?.addEventListener('scroll', visualUpdate, options);
            win.addEventListener('resize', () => update(), options);
            observer = new ResizeObserver(() => update());
            observer.observe(probe, {box:'border-box'});
            update();
        },
        dispose() {
            disposed = true;
            cancelVisual();
            observer?.disconnect();
            probe.remove();
        }
    };
}

function handOffStatic(doc, win, wrapper, exported, canvas) {
    let liveRoot = wrapper;
    let restoredScroll = false;
    const input = new AbortController(), signal = input.signal;
    const restore = [];
    let timer = 0, first = 0, second = 0, touch = false, presented = false, swapped = false, lastScroll = -Infinity;
    const defer = () => {
        if (!presented) return;
        win.clearTimeout(timer);
        timer = win.setTimeout(drop, 150);
    };
    function save(element, names) {
        const original = names.map(name => [name, element.getAttribute(name)]);
        restore.push(() => {
            for (const [name, value] of original) {
                if (value === null) element.removeAttribute(name);
                else element.setAttribute(name, value);
            }
        });
    }
    function drop() {
        if (touch || swapped) return;
        if (performance.now() - lastScroll < 120) { defer(); return; }
        swapped = true;
        input.abort();
        win.clearTimeout(timer);
        const nodes = [...doc.querySelectorAll('[data-rune-static]')];
        if (wrapper && !restoredScroll) {
            restoredScroll = true;
            const saved = Number(exported.getAttribute('data-rune-scroll-y'));
            if (Number.isFinite(saved) && saved > 0 && !(win.scrollY > 0)) {
                win.scrollTo({top:saved, behavior:'instant'});
            }
        }
        const active = doc.activeElement;
        const transfer = active && active !== doc.body && exported.contains(active);
        let focusedId;
        if (transfer) {
            for (let node = active; node && exported.contains(node); node = node.parentElement) {
                if (node.id) { focusedId = node.id; break; }
            }
        }
        const anchor = wrapper && win.scrollY > 0 &&
            [...exported.querySelectorAll('[id]')].find(node => node.getBoundingClientRect().bottom > 0);
        const id = anchor?.id, top = anchor && anchor.getBoundingClientRect().top;
        for (const node of nodes) {
            if (node.tagName === 'STYLE') {
                const previous = node.disabled;
                node.disabled = true;
                restore.push(() => { node.disabled = previous; });
                continue;
            }
            save(node, ['style','inert','aria-hidden','id','data-rune-static','data-rune-static-hidden','data-rune-scroll-y']);
            Object.assign(node.style, {position:'absolute',width:'0',height:'0',overflow:'hidden',visibility:'hidden'});
            node.inert = true;
            node.setAttribute('aria-hidden', 'true');
            node.removeAttribute('data-rune-static');
            node.removeAttribute('data-rune-scroll-y');
            node.setAttribute('data-rune-static-hidden', '');
            node.removeAttribute('id');
            for (const named of node.querySelectorAll('[id]')) { save(named, ['id']); named.removeAttribute('id'); }
        }
        if (transfer) {
            const target = focusedId && liveRoot?.querySelector('#' + cssEscape(focusedId));
            if (target?.focus) target.focus({preventScroll:true});
            else if (!wrapper) canvas.focus?.({preventScroll:true});
        }
        const live = id && liveRoot?.querySelector('#' + cssEscape(id));
        if (live) {
            const delta = live.getBoundingClientRect().top - top;
            if (Math.abs(delta) > 2) win.scrollTo({top:win.scrollY + delta, behavior:'instant'});
        }
    }
    win.addEventListener('scroll', () => { lastScroll = performance.now(); defer(); }, {signal, passive:true});
    win.addEventListener('touchstart', () => { touch = true; }, {signal, passive:true});
    const end = event => { touch = Boolean(event.touches?.length); if (!touch) defer(); };
    win.addEventListener('touchend', end, {signal, passive:true});
    win.addEventListener('touchcancel', end, {signal, passive:true});
    return {
        presented(root) {
            if (presented) return;
            presented = true;
            if (root) liveRoot = root;
            first = win.requestAnimationFrame(() => { second = win.requestAnimationFrame(drop); });
        },
        dispose() {
            input.abort();
            win.cancelAnimationFrame(first);
            win.cancelAnimationFrame(second);
            win.clearTimeout(timer);
            for (const undo of restore.reverse()) undo();
        }
    };
}
