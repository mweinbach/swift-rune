import { documentTag, installDocumentSelectionStyle, applyDocumentNode, finishDocumentNode, applyScrollX, safeHref }
    from './rune-web-document-nodes.mjs';

// The canvas owns pointer input. Its transparent sibling exposes Rune's controls in their
// actual positions to keyboard users, screen readers, and touch exploration.
const roles = {
    'scroll-view': 'group',
    icon: 'img', splitter: 'separator', 'menu-item-check-box': 'menuitemcheckbox', 'menu-item-radio': 'menuitemradio',
    'progress-bar': 'progressbar', 'radio-group': 'radiogroup', 'tab-list': 'tablist', 'scroll-bar': 'scrollbar',
    'alert-dialog': 'alertdialog'
};
// Keys and inherited scroll-into-view keep a layout box addressable. Without other
// semantics its children can be read directly. Unknown packet fields retain the group.
// A test selector id (`El.testId`) keeps the box as a role-less presentation `<div>`.
const layoutFields = new Set(['role', 'key', 'path', 'bounds', 'actions', 'states', 'testId']);
function isLayoutGroup(node) {
    return node.role === 'group' && !node.states?.length &&
        (!node.actions || node.actions.every(action => action === 'scroll-into-view')) &&
        Object.keys(node).every(key => layoutFields.has(key));
}

const fieldRoles = new Set(['textbox', 'searchbox', 'password-input', 'multiline-text-input']);
const checkedRoles = new Set(['checkbox', 'switch', 'radio', 'menuitemcheckbox', 'menuitemradio']);
const selectedRoles = new Set(['tab', 'option', 'row', 'treeitem', 'gridcell']);
const rangeInputRoles = new Set(['slider', 'spinbutton']);
const rangeAriaRoles = new Set(['slider', 'spinbutton', 'progressbar', 'meter', 'scrollbar']);
const isSecureNode = node => node.role === 'password-input' || Boolean(node.secure) || Boolean(node.states?.includes('secure'));
const isEditor = node => fieldRoles.has(node.role) || (!isSecureNode(node) && node.role === 'combobox' && node.chars != null);

function attribute(element, name, value) {
    if (value == null) {
        if (element.hasAttribute(name)) element.removeAttribute(name);
    } else if (element.getAttribute(name) !== String(value)) {
        element.setAttribute(name, value);
    }
}

let nextMount = 0;

// `App.testIdAttribute` names the attribute carrying `El.testId` (upstream 320e59160).
const RESERVED_TEST_ID_ATTRS = new Set([
    'id', 'class', 'style', 'role', 'href', 'src', 'srcset', 'sizes',
    'alt', 'title', 'type', 'name', 'value', 'tabindex', 'inert',
    'hidden', 'disabled', 'readonly', 'required', 'placeholder',
    'autocomplete', 'autocorrect', 'autocapitalize', 'inputmode',
    'spellcheck', 'dir', 'lang', 'start', 'target', 'rel',
    'width', 'height', 'loading', 'decoding', 'wrap', 'novalidate',
    'slot', 'is', 'contenteditable', 'draggable', 'popover',
]);

export function safeTestIdAttr(name) {
    if (typeof name !== 'string' || !/^[A-Za-z][A-Za-z0-9_-]*$/.test(name)) return 'data-testid';
    const lower = name.toLowerCase();
    if ((lower.startsWith('on') && !lower.includes('-')) || lower.startsWith('aria-') ||
        lower.startsWith('data-rune-') || RESERVED_TEST_ID_ATTRS.has(lower)) {
        return 'data-testid';
    }
    return lower;
}

// `globalThis.RUNE_AUTOMATION` read at mount overrides `App.webAutomation` (upstream efdfd97e1).
export function resolveAutomation(option = false) {
    const value = globalThis.RUNE_AUTOMATION;
    if (value !== undefined) {
        if (typeof value === 'string') {
            const s = value.trim().toLowerCase();
            return s !== '' && s !== '0' && s !== 'false' && s !== 'off';
        }
        return Boolean(value);
    }
    return Boolean(option);
}

const isPrintableKey = event => event.key.length === 1 || /^[^\x00-\x7f]$/u.test(event.key);

export function mountRuneAccessibility(canvas, send, documentMode = false, options = {}) {
    const testIdAttr = safeTestIdAttr(options.testIdAttribute);
    const automation = resolveAutomation(options.automation);
    const doc = canvas.ownerDocument;
    const root = doc.createElement('div');
    root.setAttribute('data-rune-a11y', '');
    root.style.cssText = 'position:absolute;opacity:0;pointer-events:none;overflow:hidden;transform-origin:top left;contain:layout style';
    root.setAttribute('role', 'document');
    if (automation) root.setAttribute('data-rune-automation', '');
    if (documentMode) {
        root.style.opacity = '1';
        root.style.color = 'transparent';
    }
    canvas.after(root);
    const live = doc.createElement('div');
    root.append(live);
    const slots = new Map();
    const recordsByKey = new Map();
    const relations = new Set();
    let relatedTargets = new Set();
    let page = documentMode;
    let rootPath;
    let focusPath;
    const idPrefix = 'rune-ax-' + ++nextMount + '-';
    const listeners = new AbortController();
    let nextID = 0;
    let viewport;
    let placement;
    let editor;
    let editorPath;
    let syncingFocus = false;

    function place() {
        if (!viewport || viewport[0] <= 0 || viewport[1] <= 0) return;
        const geometry = documentMode ? [0, 0, ...viewport, 1, 1]
            : [canvas.offsetLeft + canvas.clientLeft, canvas.offsetTop + canvas.clientTop,
            ...viewport, canvas.clientWidth / viewport[0], canvas.clientHeight / viewport[1]];
        if (placement && geometry.every((value, i) => value === placement[i])) return;
        placement = geometry;
        const [x, y, w, h, sx, sy] = geometry;
        root.style.left = x + 'px';
        root.style.top = y + 'px';
        root.style.width = w + 'px';
        root.style.height = h + 'px';
        root.style.transform = 'scale(' + sx + ',' + sy + ')';
        if (!documentMode) root.style.contain = 'strict';
    }

    function create(node) {
        const field = isEditor(node);
        const range = rangeInputRoles.has(node.role) && !!node.range;
        const box = doc.createElement(documentTag(node));
        box.style.cssText = 'box-sizing:border-box;position:absolute;pointer-events:none;margin:0;padding:0;border:0';
        if (box.localName === 'button') box.type = 'button';
        if (box.localName === 'li') box.style.listStyle = 'none';
        const text = node.role === 'text' ? doc.createTextNode('') : null;
        if (text) box.append(text);
        let control = box;
        if (field || range) {
            // An unfocused editor can be found by reading, tabbing or touch. The active
            // editor occupies the same slot with its real native selection and IME.
            control = doc.createElement(node.role === 'multiline-text-input' ? 'textarea' : 'input');
            if (control.tagName === 'INPUT') {
                control.type = range ? (node.role === 'spinbutton' ? 'number' : 'range')
                    : isSecureNode(node) ? 'password'
                    : node.role === 'searchbox' ? 'search' : 'text';
            }
            control.style.cssText = 'box-sizing:border-box;width:100%;height:100%;margin:0;padding:0;border:0;pointer-events:none';
            box.append(control);
        }
        control.id = idPrefix + ++nextID;
        control.dataset.runeTarget = node.path;
        return { box, control, field, range, text, node, bounds: node.bounds, children: [], parent: null, rect: null };
    }

    function position(record) {
        const [left, top, w, h] = record.bounds;
        const width = Math.max(0, w), height = Math.max(0, h);
        const old = record.rect, style = record.box.style;
        if (old && left === old[0] && top === old[1] && width === old[2] && height === old[3]) return;
        if (!old || left !== old[0]) style.left = left + 'px';
        if (!old || top !== old[1]) style.top = top + 'px';
        if (!old || width !== old[2]) style.width = width + 'px';
        if (!old || height !== old[3]) style.height = height + 'px';
        record.rect = [left, top, width, height];
    }

    function apply(record, node) {
        const { box, control, field } = record;
        const states = new Set(node.states);
        const secure = isSecureNode(node);
        box.style.overflow = states.has('clips') ? 'hidden' : 'visible';

        // Never prune role="none" or role="presentation" subtrees (r465): keep element + descendants.
        const rawRole = roles[node.role] ?? node.role;
        const role = secure && rawRole === 'combobox' ? 'textbox' : rawRole;
        record.layoutGroup = !page && isLayoutGroup(node);
        if (secure) {
            // Strip combobox role from secure fields (#2304).
            if (control.getAttribute('role') === 'combobox') control.removeAttribute('role');
        } else if ((!field || role === 'combobox') && role !== 'text') {
            attribute(control, 'role', record.layoutGroup && !relatedTargets.has(record) ? 'presentation' : role);
        }
        if (box.localName === 'ol' && node.listStart != null) {
            attribute(box, 'start', Math.trunc(node.listStart));
        } else if (box.hasAttribute('start')) {
            box.removeAttribute('start');
        }
        if (control.localName === 'button') control.disabled = states.has('disabled');
        if (role === 'text') {
            const name = Array.isArray(node.runs) ? '' : node.name ?? '';
            if (!record.inlineFlow && (!page || node.documentText == null) && record.text.data !== name) record.text.data = name;
            applyRuns(record, node);
        } else {
            attribute(control, 'aria-label', node.name);
        }
        // Mirror dir and lang attributes (#2053).
        attribute(box, 'dir', node.dir || (node.rtl === true ? 'rtl' : node.rtl === false ? 'ltr' : null));
        attribute(box, 'lang', node.lang || null);
        // Inline link help and node description mirror as aria-description (#1739).
        attribute(control, 'aria-description', node.description ?? node.help ?? null);
        attribute(control, 'aria-roledescription', node.roleDescription ?? null);
        attribute(control, 'aria-keyshortcuts', node.shortcut ?? null);
        attribute(control, 'aria-placeholder', node.placeholder ?? null);
        attribute(control, 'aria-disabled', (states.has('disabled') || node.ariaDisabled) ? 'true' : null);
        attribute(control, 'aria-readonly', (states.has('read-only') || node.readOnly) ? 'true' : null);
        attribute(control, 'aria-invalid', (states.has('invalid') || node.invalid) ? 'true' : null);
        attribute(control, 'aria-modal', states.has('modal') ? 'true' : null);
        attribute(control, 'aria-busy', (node.busy || states.has('busy')) ? 'true' : null);
        attribute(control, 'aria-sort', node.sort ?? null);
        attribute(control, 'aria-current', node.current ?? null);
        attribute(control, 'aria-orientation', node.orientation ?? null);
        attribute(control, 'aria-multiselectable', (node.multiselectable || states.has('multiselectable')) ? 'true' : null);
        attribute(control, 'aria-required', (node.required || states.has('required')) ? 'true' : null);
        attribute(control, 'aria-multiline', (node.role === 'multiline-text-input' || node.multiline) ? 'true' : null);
        attribute(control, 'aria-level', node.level ?? (role === 'heading' ? 2 : null));
        attribute(control, 'aria-posinset', node.position ?? null);
        // A known position without a total (virtual rows, upstream 42b15002b) is `aria-setsize="-1"`.
        attribute(control, 'aria-setsize', node.setSize ?? (node.position != null ? -1 : null));
        attribute(control, 'aria-rowcount', node.rowCount ?? null);
        attribute(control, 'aria-colcount', node.colCount ?? null);
        attribute(control, 'aria-rowindex', node.rowIndex ?? null);
        attribute(control, 'aria-colindex', node.colIndex ?? null);
        attribute(control, 'aria-live', node.live ?? (states.has('live-polite') ? 'polite' : states.has('live-assertive') ? 'assertive' : null));
        if (secure) {
            // Strip combobox/popup/autocomplete/activedescendant/controls metadata from secure inputs (#2304).
            for (const name of ['aria-haspopup', 'aria-autocomplete', 'aria-activedescendant', 'aria-controls', 'aria-expanded', 'aria-owns']) {
                attribute(control, name, null);
            }
        } else {
            attribute(control, 'aria-haspopup', node.hasPopup ?? null);
            attribute(control, 'aria-autocomplete', node.autoComplete ?? null);
            attribute(control, 'aria-expanded', states.has('expanded') ? true : states.has('collapsed') ? false : (node.expanded != null ? Boolean(node.expanded) : null));
            attribute(control, 'aria-owns', node.owns ?? null);
        }
        const selectable = role === 'tab' || role === 'option' || states.has('selected') || states.has('unselected');
        attribute(control, 'aria-selected', selectable && selectedRoles.has(role) ? states.has('selected') : null);
        if (checkedRoles.has(role) || (role === 'button' && (node.pressed != null || states.has('checked') || states.has('unchecked') || states.has('mixed')))) {
            const checked = node.pressed != null ? node.pressed
                : states.has('mixed') || node.value === 'mixed' ? 'mixed'
                : states.has('checked') || states.has('selected') || node.value === 'true';
            attribute(control, role === 'button' ? 'aria-pressed' : 'aria-checked', checked);
            if (role === 'button') attribute(control, 'aria-checked', null);
        } else {
            attribute(control, 'aria-pressed', null);
            if (!checkedRoles.has(role)) attribute(control, 'aria-checked', null);
        }
        attribute(control, 'aria-valuenow', node.range?.[0] ?? null);
        attribute(control, 'aria-valuemin', node.range?.[1] ?? null);
        attribute(control, 'aria-valuemax', node.range?.[2] ?? null);
        attribute(control, 'aria-valuetext', (node.range || rangeAriaRoles.has(role)) ? (node.valueText ?? node.value ?? null) : null);
        if (box.localName === 'a' && !page) {
            const href = !states.has('disabled') ? safeHref(node.url) : null;
            if (href) {
                if (box.getAttribute('href') !== href) box.setAttribute('href', href);
                if (/^(?:https?:\/\/|mailto:)/i.test(href)) {
                    box.target = '_blank';
                    box.rel = 'noopener noreferrer';
                } else {
                    box.removeAttribute('target');
                    box.removeAttribute('rel');
                }
            } else {
                box.removeAttribute('href');
                box.removeAttribute('target');
                box.removeAttribute('rel');
            }
        }
        const actions = node.actions ?? [];
        const reachable = !states.has('disabled') && (node.focusable || actions.includes('focus') || actions.includes('press'));
        attribute(control, 'tabindex', reachable ? 0 : field || control.localName === 'button' ? -1 : null);
        if (record.range) {
            const [value, min, max, step] = node.range;
            control.min = min;
            control.max = max;
            control.step = step > 0 ? step : 'any';
            control.value = value;
            control.disabled = states.has('disabled');
        } else if (field) {
            const text = secure ? '' : node.value ?? '';
            if (control.value !== text) control.value = text;
            control.readOnly = states.has('read-only');
            control.disabled = states.has('disabled');
        }
        if (page) applyDocumentNode(record, node, send);
        // The active editor carries the field's selector while it occupies the slot (`fti`).
        attribute(control, testIdAttr, editorPath === node.path && editor && record.field && !automation &&
            node.role !== 'combobox' ? null : node.testId || null);
        if (automation) {
            // Playwright actionability: enabled controls take the pointer and forward it to the canvas.
            const actionable = !states.has('disabled') && !node.ariaDisabled &&
                (record.field || record.range || box.localName === 'a' || reachable || actions.includes('press'));
            const events = actionable ? 'auto' : 'none';
            if (box.style.pointerEvents !== events) box.style.pointerEvents = events;
            if (control !== box && control.style.pointerEvents !== events) control.style.pointerEvents = events;
        }
        record.node = node;
        record.bounds = node.bounds;
    }

    // `positionedText` lines and inline links sit at their own scaled boxes over the canvas
    // (upstream 4713dca96); their concatenated text is the exact reading-order source text.
    function applyRuns(record, node) {
        const runs = Array.isArray(node.runs) ? node.runs : null;
        const signature = runs ? JSON.stringify(runs) : '';
        if (record.runsSignature === signature) return;
        record.runsSignature = signature;
        for (const element of record.runElements ?? []) element.remove();
        record.runElements = [];
        if (!runs) return;
        for (const run of runs) {
            const linked = run.link != null && run.path != null;
            const element = doc.createElement(linked ? 'a' : 'span');
            let css = 'white-space:pre;margin:0;padding:0;border:0;';
            if (Array.isArray(run.rect)) {
                const [x, y, w, h] = run.rect;
                css += `position:absolute;left:${x}px;top:${y}px;width:${Math.max(0, w)}px;height:${Math.max(0, h)}px;` +
                    `line-height:${Math.max(0, h)}px;overflow:hidden;`;
            }
            css += `pointer-events:${(page || automation) && linked ? 'auto' : 'none'};`;
            element.style.cssText = css;
            element.textContent = run.text ?? '';
            if (linked) {
                const href = safeHref(run.href);
                if (href) element.setAttribute('href', href);
                else { element.setAttribute('role', 'link'); element.tabIndex = 0; }
                element.dataset.runeLink = String(run.link);
                attribute(element, 'aria-description', run.description ?? null);
            }
            record.box.append(element);
            record.runElements.push(element);
        }
    }

    function attachEditor(next, key) {
        if (editorPath !== key) {
            const old = slots.get(editorPath);
            if (old?.field) {
                old.control.hidden = false;
                attribute(old.control, testIdAttr, old.node.testId || null);
            }
        }
        editor = next;
        editorPath = key;
        const slot = slots.get(key);
        if (!editor) return;
        if (!slot?.field || automation) {
            // Automation keeps the mirror <input>/<textarea> mounted while focused so fill(),
            // inputValue() and toHaveValue() resolve one stable control (upstream efdfd97e1).
            if (editor.parentNode !== doc.body) doc.body.append(editor);
            editor.style.cssText = 'position:fixed;top:0;left:0;width:1px;height:1px;opacity:0;pointer-events:none;font-size:16px';
            editor.tabIndex = -1;
            attribute(editor, testIdAttr, null);
            return;
        }
        const secure = isSecureNode(slot.node);
        slot.control.hidden = true;
        if (editor.parentNode !== slot.box) slot.box.append(editor);
        editor.style.cssText = 'box-sizing:border-box;position:absolute;inset:0;width:100%;height:100%;opacity:0;pointer-events:none;margin:0;padding:0;border:0;font-size:16px';
        editor.tabIndex = 0;
        const baseAttrs = ['aria-description', 'aria-roledescription', 'aria-invalid', 'aria-readonly',
            'aria-placeholder', 'aria-required', 'aria-current', 'aria-disabled'];
        const popupAttrs = ['role', 'aria-activedescendant', 'aria-controls', 'aria-expanded', 'aria-haspopup', 'aria-autocomplete', 'aria-owns'];
        for (const name of baseAttrs) {
            attribute(editor, name, slot.control.getAttribute(name));
        }
        for (const name of popupAttrs) {
            attribute(editor, name, secure ? null : slot.control.getAttribute(name));
        }
        // The focused text input proxy owns the selector; a mirrored combobox keeps its own (`fti`).
        const testId = slot.node.role !== 'combobox' ? slot.node.testId || null : null;
        attribute(editor, testIdAttr, testId);
        attribute(slot.control, testIdAttr, testId ? null : slot.node.testId || null);
        editor.readOnly = slot.control.readOnly;
    }

    function forgetKey(record) {
        const key = record.node.key;
        const members = recordsByKey.get(key);
        if (!members) return;
        members.delete(record);
        if (!members.size) recordsByKey.delete(key);
    }

    function rememberKey(record, key) {
        if (key == null) return;
        let members = recordsByKey.get(key);
        if (!members) recordsByKey.set(key, members = new Set());
        members.add(record);
    }

    function findKeyedTarget(scopeStart, keyName) {
        if (!keyName) return null;
        const byPath = slots.get(keyName);
        if (byPath) return byPath;
        const choices = recordsByKey.get(keyName);
        let scope = scopeStart, target = null;
        while (choices?.size && scope && root.contains(scope) && !target) {
            for (const candidate of choices) {
                if (scope.contains(candidate.box) && (!target ||
                    (target.box.compareDocumentPosition(candidate.box) & Node.DOCUMENT_POSITION_PRECEDING))) {
                    target = candidate;
                }
            }
            scope = scope.parentElement;
        }
        return target;
    }

    function resolveTarget(record) {
        if (isSecureNode(record.node)) {
            attribute(record.control, 'aria-activedescendant', null);
            attribute(record.control, 'aria-controls', null);
            return null;
        }
        const target = findKeyedTarget(record.box, record.node.activeDescendant);
        attribute(record.control, 'aria-activedescendant', target?.control.id ?? null);
        let controlsId = null;
        if (record.node.controls) {
            const explicit = findKeyedTarget(record.box, record.node.controls);
            controlsId = explicit?.control.id ?? record.node.controls;
        } else if (record.node.role === 'combobox') {
            const popup = target?.box.closest('[role=listbox],[role=tree],[role=grid]');
            controlsId = popup?.id || null;
        }
        attribute(record.control, 'aria-controls', controlsId);
        return target;
    }

    function insertAt(parent, box, anchor) {
        if (box === anchor) return;
        // A DOM move preserves an active field's selection and ongoing IME composition.
        if (box.isConnected && parent.isConnected && parent.moveBefore) parent.moveBefore(box, anchor);
        else parent.insertBefore(box, anchor);
    }

    function orderChildren(parent) {
        let previous = parent.field || parent.range ? parent.control : parent.text;
        for (const path of parent.children) {
            const record = slots.get(path);
            if (!record || record.parent !== parent.node.path) continue;
            const anchor = previous ? previous.nextSibling : parent.box.firstChild;
            insertAt(parent.box, record.box, anchor);
            previous = record.box;
        }
    }

    // Older reactors send a complete tree. It uses the same retained slots as newer delta packets.
    function flatten(rootNode) {
        const nodes = [], children = Object.create(null);
        function visit({children: descendants = [], ...node}, parentX, parentY) {
            const [x, y, width, height] = node.bounds;
            node.bounds = [x - parentX, y - parentY, width, height];
            nodes.push(node);
            children[node.path] = descendants.map(child => child.path);
            for (const child of descendants) visit(child, x, y);
        }
        visit(rootNode, 0, 0);
        return {rootPath: rootNode.path, nodes, children};
    }

    function sync(packet) {
        page = documentMode || (packet.document ?? page);
        if (page) installDocumentSelectionStyle(root);
        if (packet.dir !== undefined) attribute(root, 'dir', packet.dir || null);
        if (packet.lang !== undefined) attribute(root, 'lang', packet.lang || null);
        const patch = packet.root ? flatten(packet.root) : packet;
        if (patch.bounds && !patch.nodes && !patch.children && !patch.removed &&
            patch.rootPath == null && packet.width == null && !packet.announcement) {
            for (const [path, bounds] of Object.entries(patch.bounds)) {
                const record = slots.get(path);
                if (record) {
                    record.bounds = bounds;
                    position(record);
                }
            }
            return;
        }
        const previousFocus = focusPath;
        const active = doc.activeElement;
        const ownsFocus = active === canvas || root.contains(active);
        let relationsChanged = false, editorChanged = false;
        const positions = new Set(), parents = new Set(), textParents = new Set();
        const nodes = patch.nodes ?? [];
        const removed = new Set(patch.removed ?? []);
        if (patch.rootPath != null) {
            rootPath = patch.rootPath;
            const paths = new Set(nodes.map(node => node.path));
            for (const path of slots.keys()) if (!paths.has(path)) removed.add(path);
        }
        const removedParents = new Set();
        for (const path of removed) {
            const record = slots.get(path);
            if (!record) continue;
            forgetKey(record);
            relations.delete(record);
            if (focusPath === path) focusPath = null;
            if (editorPath === path) editorChanged = true;
            removedParents.add(record.parent);
            record.box.remove();
            slots.delete(path);
            relationsChanged = true;
        }
        for (const path of removedParents) {
            const parent = slots.get(path);
            if (parent && !Object.hasOwn(patch.children ?? {}, path)) {
                parent.children = parent.children.filter(child => !removed.has(child));
            }
        }
        for (const node of nodes) {
            let record = slots.get(node.path);
            const previous = record?.node;
            if (record && (previous.role !== node.role || record.box.localName !== documentTag(node) || record.field !== isEditor(node) ||
                record.range !== (rangeInputRoles.has(node.role) && !!node.range))) {
                const replaced = record;
                forgetKey(replaced);
                relations.delete(replaced);
                replaced.box.remove();
                record = create(node);
                record.parent = replaced.parent;
                record.children = replaced.children;
                parents.add(record.parent);
                parents.add(node.path);
                slots.set(node.path, record);
                rememberKey(record, node.key);
                relationsChanged = true;
            } else if (!record) {
                record = create(node);
                slots.set(node.path, record);
                rememberKey(record, node.key);
                relationsChanged = true;
            } else if (previous.key !== node.key) {
                forgetKey(record);
                rememberKey(record, node.key);
                relationsChanged = true;
            }
            if ((node.activeDescendant || node.controls) && !isSecureNode(node)) relations.add(record);
            else relations.delete(record);
            if (page && previous?.anchor !== node.anchor) relationsChanged = true;
            if (page && (previous?.inlineStart != null || node.inlineStart != null)) textParents.add(record.parent);
            if (previous?.activeDescendant !== node.activeDescendant || previous?.controls !== node.controls) {
                relationsChanged = true;
                if (!node.activeDescendant) attribute(record.control, 'aria-activedescendant', null);
                if (!node.controls && !node.activeDescendant) attribute(record.control, 'aria-controls', null);
            }
            positions.add(node.path);
            apply(record, node);
            if (node.states?.includes('focused')) focusPath = node.path;
            else if (focusPath === node.path) focusPath = null;
            if (editorPath === node.path) editorChanged = true;
        }
        for (const [path, bounds] of Object.entries(patch.bounds ?? {})) {
            const record = slots.get(path);
            if (!record) continue;
            positions.add(path);
            record.bounds = bounds;
        }
        for (const [path, children] of Object.entries(patch.children ?? {})) {
            const parent = slots.get(path);
            if (!parent) continue;
            if (children.length !== parent.children.length || children.some((child, i) => child !== parent.children[i])) {
                parent.children = children;
                parents.add(path);
                relationsChanged = true;
            }
            for (const child of children) {
                const record = slots.get(child);
                if (!record || record.parent === path) continue;
                record.parent = path;
                parents.add(path);
            }
        }
        const rootNode = slots.get(rootPath);
        if (rootNode) {
            rootNode.parent = null;
            if (rootNode.box.parentNode !== root) insertAt(root, rootNode.box, root.firstChild);
        }
        // Mount parents before their children. A keyed branch can move above its old parent
        // during one update, and inserting it in the old order would form a temporary cycle.
        const ordered = new Set();
        function order(path) {
            if (ordered.has(path)) return;
            ordered.add(path);
            const parent = slots.get(path);
            if (!parent) return;
            for (let p = parent.parent; p != null; p = slots.get(p)?.parent) {
                if (parents.has(p)) order(p);
            }
            orderChildren(parent);
        }
        for (const path of parents) order(path);
        for (const path of positions) {
            const record = slots.get(path);
            if (record) position(record);
        }
        if (page) {
            const changed = new Set([...positions, ...parents, ...removedParents, ...textParents]);
            for (const path of changed) {
                const record = slots.get(path);
                if (record) finishDocumentNode(record, slots);
            }
        }
        if (relationsChanged && (relations.size || relatedTargets.size)) {
            const targets = new Set();
            for (const record of relations) {
                const target = resolveTarget(record);
                if (target) targets.add(target);
            }
            for (const target of relatedTargets) {
                if (target.layoutGroup && !targets.has(target)) attribute(target.control, 'role', 'presentation');
            }
            for (const target of targets) {
                if (target.layoutGroup && !relatedTargets.has(target)) attribute(target.control, 'role', 'group');
            }
            relatedTargets = targets;
        }
        if (packet.width != null && packet.height != null) {
            viewport = [packet.width, packet.height];
            place();
        }
        if (packet.announcement) {
            live.setAttribute('aria-live', packet.announcement.live);
            live.textContent = packet.announcement.text;
        }
        if (editorChanged || (editor && relationsChanged)) attachEditor(editor, editorPath);
        const focused = slots.get(focusPath);
        const changedFocus = focusPath !== previousFocus || doc.activeElement !== active || active === canvas;
        const restore = changedFocus && focused && !focused.field ? focused.control : active;
        if (ownsFocus && restore?.isConnected && doc.activeElement !== restore) {
            syncingFocus = true;
            try { restore.focus({ preventScroll: true }); } finally { syncingFocus = false; }
        }
    }

    function handle(event) {
        if (syncingFocus || event.target === editor) return;
        const target = event.target.closest('[data-rune-target]');
        const record = target && slots.get(target.dataset.runeTarget);
        if (!record || record.node.states?.includes('disabled') || record.node.ariaDisabled) return;
        const actions = record.node.actions ?? [];
        if (page && record.box.localName === 'a' && record.box.hasAttribute('href') &&
            (event.type === 'click' || event.type === 'keydown' && (event.key === 'Enter' || event.key === ' '))) return;
        if (event.type === 'input') {
            if (record.range && actions.includes('set-value') && Number.isFinite(target.valueAsNumber)) {
                send({kind: 'accessibility', action: 'set-value', key: record.node.path, number: target.valueAsNumber});
            } else if (automation && record.field) {
                // Direct value replacement for fill()/type() on the mounted mirror control (`a11y_value`).
                send({kind: 'accessibility', action: 'set-value', key: record.node.path, text: target.value});
            }
            return;
        }
        // A forwarded pointer already pressed the control through the canvas pipeline.
        if (automation && (event.type === 'click' || event.type === 'focusin') && forwarded(event)) {
            if (event.type === 'click' && !(record.box.localName === 'a' && record.box.hasAttribute('href'))) event.preventDefault();
            return;
        }
        let action;
        // An inline link run of a positioned text activates its own `TextLink` (`a11y_link`).
        const linkRun = event.target.closest?.('[data-rune-link]');
        if (linkRun && (event.type === 'click' || event.type === 'keydown' && (event.key === 'Enter' || event.key === ' '))) {
            const key = record.node.path + '#link-' + linkRun.dataset.runeLink;
            if (send({ kind: 'accessibility', key, action: 'press' })) event.preventDefault();
            return;
        }
        if (event.type === 'focusin') action = actions.includes('focus') ? 'focus' : record.field ? 'press' : undefined;
        else if (event.type === 'click') action = 'press';
        else if (event.type === 'keydown') {
            if (event.key === 'Tab' || event.isComposing) return;
            // The mirror control edits its own value; its `input` event carries the replacement.
            if (automation && record.field && (isPrintableKey(event) || event.key === 'Backspace' || event.key === 'Delete')) return;
            if (event.key === 'Enter' || event.key === ' ') {
                if (event.repeat) { event.preventDefault(); return; }
                action = 'press';
            } else if (['ArrowUp', 'ArrowRight'].includes(event.key)) action = 'increment';
            else if (['ArrowDown', 'ArrowLeft'].includes(event.key)) action = 'decrement';
        }
        if (action && actions.includes(action) && send({ kind: 'accessibility', key: record.node.path, action })) {
            event.preventDefault();
        } else if (event.type === 'keydown') {
            if (send({kind: 'key', key: event.key, code: event.code, shift: event.shiftKey, alt: event.altKey,
                ctrl: event.ctrlKey, cmd: event.metaKey})) event.preventDefault();
        }
    }
    function syncScrollX(updates) {
        if (!Array.isArray(updates)) return;
        for (const item of updates) {
            const record = slots.get(item.path);
            if (record) applyScrollX(record, item.x, item.rtl);
        }
    }

    for (const type of ['focusin', 'click', 'keydown', 'input']) root.addEventListener(type, handle, { signal: listeners.signal });

    // Automation mode (upstream efdfd97e1): a pointer on a mirrored control reaches Rune through the
    // canvas pipeline exactly once, so hover, press, drag and secondary menus behave as on the canvas.
    const pointers = new Map();
    let forwardedClick = -Infinity;
    function forwarded(event) {
        if (pointers.size) return true;
        return event.type === 'click' && performance.now() - forwardedClick < 500;
    }
    function forwardPointer(type, event) {
        const init = {
            bubbles: true, cancelable: true, composed: true,
            clientX: event.clientX, clientY: event.clientY, screenX: event.screenX, screenY: event.screenY,
            button: event.button, buttons: event.buttons, pointerId: event.pointerId ?? 1,
            pointerType: event.pointerType || 'mouse', isPrimary: event.isPrimary ?? true,
            pressure: event.pressure ?? 0, width: event.width ?? 1, height: event.height ?? 1,
            shiftKey: event.shiftKey, ctrlKey: event.ctrlKey, altKey: event.altKey, metaKey: event.metaKey,
        };
        canvas.dispatchEvent(new PointerEvent(type, init));
    }
    function mirroredTarget(event) {
        const target = event.target?.closest?.('[data-rune-target]');
        const record = target && root.contains(target) && slots.get(target.dataset.runeTarget);
        return record && !record.node.states?.includes('disabled') && !record.node.ariaDisabled ? record : null;
    }
    if (automation && !documentMode) {
        const secondary = event => event.button === 2 || (event.button === 0 && event.ctrlKey && /Mac/.test(navigator.platform));
        root.addEventListener('pointerdown', event => {
            const record = mirroredTarget(event);
            if (!record) return;
            // A plain primary press on a real link keeps the browser's own navigation.
            if (record.box.localName === 'a' && record.box.hasAttribute('href') && !secondary(event)) return;
            pointers.set(event.pointerId ?? 1, record.node.path);
            forwardPointer('pointerdown', event);
        }, { capture: true, signal: listeners.signal });
        root.addEventListener('pointermove', event => {
            if (pointers.has(event.pointerId ?? 1) || mirroredTarget(event)) forwardPointer('pointermove', event);
        }, { capture: true, passive: true, signal: listeners.signal });
        for (const type of ['pointerup', 'pointercancel']) {
            doc.addEventListener(type, event => {
                const id = event.pointerId ?? 1;
                if (!pointers.has(id)) return;
                pointers.delete(id);
                if (type === 'pointerup') forwardedClick = performance.now();
                forwardPointer(type, event);
            }, { capture: true, signal: listeners.signal });
        }
        root.addEventListener('contextmenu', event => {
            if (mirroredTarget(event)) event.preventDefault();
        }, { capture: true, signal: listeners.signal });
    }
    return {
        root, sync, syncScrollX, place, attachEditor, automation, testIdAttribute: testIdAttr,
        dispose() {
            listeners.abort();
            slots.clear();
            recordsByKey.clear();
            relations.clear();
            relatedTargets.clear();
            root.remove();
        }
    };
}
