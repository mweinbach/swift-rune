// Inline embeds need their owning container (including any mirrored fields).
// A full-window app also owns the document-level popup and accessibility nodes.
export function mountFullScreen(canvas, embedded, signal, send) {
    const doc = canvas.ownerDocument;
    const target = () => embedded ? canvas.parentElement ?? canvas : doc.documentElement ?? canvas;
    function active() {
        const element = doc.fullscreenElement ?? doc.webkitFullscreenElement;
        return !!element && (element === target() || element === canvas || (!embedded && element === doc.body));
    }
    let reported = false;
    function changed() {
        const current = active();
        if (signal.aborted || current === reported) return;
        reported = current;
        send({kind:'fullscreen',active:current});
    }
    doc.addEventListener('fullscreenchange',changed,{signal});
    doc.addEventListener('webkitfullscreenchange',changed,{signal});
    if (active()) queueMicrotask(changed);

    return function apply(command) {
        if (signal.aborted || !(command >= 1 && command <= 3)) return;
        const was = active();
        const enter = command === 1 ? !was : command === 2;
        if (was === enter) return;
        if (enter && doc.fullscreenEnabled === false && !doc.webkitFullscreenEnabled) return;
        const receiver = enter ? target() : doc;
        const fn = enter
            ? receiver.requestFullscreen ?? receiver.webkitRequestFullscreen
            : receiver.exitFullscreen ?? receiver.webkitExitFullscreen;
        if (typeof fn !== 'function') return;
        // Run synchronously while the input event still holds user activation.
        // Only fullscreenchange confirms that the request actually succeeded.
        try {
            const result = fn.call(receiver);
            if (result && typeof result.then === 'function') result.then(() => {}, () => {});
        } catch {}
    };
}
