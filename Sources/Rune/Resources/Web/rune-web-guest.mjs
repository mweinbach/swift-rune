// Shared bounded download for the optional syntax, Mermaid and spelling guests.
// Enforce the actual byte count even without a trustworthy Content-Length.
async function download(response, maximumBytes) {
    const type = response.headers?.get('content-type')?.split(';')[0]?.trim().toLowerCase();
    if (type === 'text/html' || type === 'application/xhtml+xml') throw new Error('HTML in place of Wasm guest');
    if (!response.ok) {
        throw Object.assign(new Error(`Invalid Wasm guest response (HTTP ${response.status})`), {status: response.status});
    }
    if (Number(response.headers?.get('content-length')) > maximumBytes) throw new Error('Oversized Wasm guest response');
    const reader = response.body?.getReader?.();
    if (!reader) {
        const bytes = new Uint8Array(await response.arrayBuffer());
        if (bytes.byteLength > maximumBytes) throw new Error('Oversized Wasm guest response');
        return bytes;
    }
    let length = 0;
    const chunks = [];
    try {
        for (;;) {
            const {done, value} = await reader.read();
            if (done) break;
            if (value.byteLength > maximumBytes - length) {
                await reader.cancel();
                throw new Error('Oversized Wasm guest');
            }
            length += value.byteLength;
            chunks.push(value);
        }
    } finally {
        reader.releaseLock();
    }
    const bytes = new Uint8Array(length);
    let offset = 0;
    for (const chunk of chunks) {
        bytes.set(chunk, offset);
        offset += chunk.byteLength;
    }
    return bytes;
}

export async function fetchRuneGuest(url, signal, maximumBytes, validateHeader, validateModule) {
    const bytes = await download(await fetch(url, {signal}), maximumBytes);
    if (!validateHeader(bytes)) throw new Error('Invalid Wasm guest header');
    let module;
    if (typeof WebAssembly.compileStreaming === 'function' && typeof Response === 'function') {
        try {
            module = await WebAssembly.compileStreaming(new Response(bytes, {headers: {'Content-Type': 'application/wasm'}}));
        } catch { /* Some engines expose the method without supporting streams here. */ }
    }
    module ??= await WebAssembly.compile(bytes);
    if (!validateModule(module)) throw new Error('Unsupported Wasm guest interface');
    return module;
}
