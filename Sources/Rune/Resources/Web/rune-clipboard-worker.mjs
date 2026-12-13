import { encodeRows } from './rune-clipboard-image.mjs';

self.onmessage = async ({ data: { width, height, bytes, premul, maxBytes } }) => {
    try {
        const result = await encodeRows(width, height, bytes, premul, maxBytes, 0);
        self.postMessage(result, result.png ? [result.png.buffer] : []);
    } catch {
        // CompressionStream can exist on the page but not in its workers.
        self.postMessage({ fallback: true });
    }
};
