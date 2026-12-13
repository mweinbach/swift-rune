// A per-canvas credential form lets password managers fill the corresponding
// username/password without requiring a second Rune field to take focus.
let nextForm = 0;

export function mountRuneCredentials(doc, signal, send) {
    const form = doc.createElement('form');
    do { form.id = 'rune-credentials-' + ++nextForm; } while (doc.getElementById(form.id));
    form.setAttribute('novalidate', '');
    form.setAttribute('autocomplete', 'on');
    form.style.cssText = 'position:fixed;left:0;top:0;width:0;height:0;margin:0;padding:0;border:0;overflow:visible;pointer-events:none';
    form.addEventListener('submit', event => event.preventDefault(), { signal });
    const input = doc.createElement('input');
    input.type = 'text';
    input.setAttribute('aria-label', 'Text input');
    input.setAttribute('autocapitalize', 'sentences');
    const password = doc.createElement('input');
    password.type = 'password';
    password.setAttribute('aria-label', 'Password input');
    password.setAttribute('autocomplete', 'current-password');
    password.setAttribute('autocorrect', 'off');
    password.setAttribute('autocapitalize', 'off');
    password.spellcheck = false;
    // The accessibility mirror may reparent the active proxy into a field.
    // An explicit form owner preserves its pairing through those moves.
    for (const field of [input, password]) field.setAttribute('form', form.id);
    form.append(input, password);
    doc.body.append(form);
    let peer = null, secondary = null;
    function sync(active, next) {
        peer = next?.key && next.peer?.key && next.key !== next.peer.key &&
            Boolean(next.secure) !== Boolean(next.peer.secure) ? next.peer : null;
        secondary = peer ? (peer.secure ? password : input) : null;
        for (const field of [input, password]) {
            const paired = field === secondary;
            field.hidden = field.inert = !paired && field !== active;
            if (field !== active || field === password) field.value = '';
            if (field !== active && field.parentNode !== form) {
                if (field === input) form.prepend(input);
                else form.append(password);
            }
            if (!paired) {
                field.removeAttribute('aria-hidden');
                continue;
            }
            field.tabIndex = -1;
            field.readOnly = false;
            field.setAttribute('aria-hidden', 'true');
            if (field === password) {
                field.setAttribute('autocomplete', peer.autofill || 'current-password');
                field.name = peer.autofill === 'new-password' ? 'new-password' : 'password';
            } else {
                field.type = peer.htmlType === 'email' ? 'email' : 'text';
                field.setAttribute('autocomplete', peer.autofill || 'username');
                field.name = peer.autofill === 'email' ? 'email' : 'username';
            }
        }
    }
    function acceptInactive(field) {
        const text = field.value;
        // Always clear native values before a callback can trigger focus sync.
        field.value = '';
        if (field === secondary && peer) send({kind:'autofill', key:peer.key, text, secure:field === password});
    }
    function dispose() {
        peer = secondary = null;
        input.value = password.value = '';
        input.remove();
        password.remove();
        form.remove();
    }
    return { form, input, password, sync, acceptInactive, dispose };
}
