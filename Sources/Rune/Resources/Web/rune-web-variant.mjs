import {instantiateRuneBrowser, mountRuneBrowser} from './rune-web.mjs';

// A renderer is selected before instantiation. The Swift reactor and fonts are
// identical for both backends. Only the selected JavaScript renderer is loaded.
export async function mountRuneVariant(backend, defaultURL, options = {}) {
    const {canvas, createWasi, imports = {}, browser, mount, module_or_path: source = defaultURL} = options;
    const wasi = createWasi ? await createWasi() : options.wasi;
    if (!wasi?.initialize || !wasi.wasiImport) {
        throw new Error('Supply runtime.createWasi returning a WASI Preview 1 host with wasiImport and initialize');
    }
    const binary = typeof source === 'string' || source instanceof URL ? fetch(source) : source;
    const {instance} = await instantiateRuneBrowser(binary, {
        ...imports, wasi_snapshot_preview1: wasi.wasiImport
    }, browser);
    wasi.initialize(instance);
    const app = mountRuneBrowser(canvas, instance, {...mount, backend});
    try {
        await app.ready;
        return app;
    } catch (error) {
        app.dispose();
        throw error;
    }
}
