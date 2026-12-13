// The calibrated effective sigmas of the seven Metal backdrop pyramid levels.
export const backdropSigmas = new Float32Array([1.58, 4.53, 9.62, 19.51, 39.15, 78.36, 156.2]);
export const roundUp = (value, step) => Math.ceil(value / step) * step;

export function gaussianTaps(sigma, scale) {
    const effective = Math.sqrt(Math.max(1e-6, sigma * sigma - (scale * scale - 1) / 4)) / scale;
    if (effective < 0.05) return new Float32Array([0, 1, 0, 0]);
    const radius = Math.min(254, Math.ceil(effective * 3));
    const raw = [1];
    let total = 1;
    for (let k = 1; k <= radius; k++) {
        raw[k] = Math.exp(-k * k / (2 * effective * effective));
        total += 2 * raw[k];
    }
    const taps = [0, 1 / total, 0, 0];
    for (let k = 1; k <= radius; k += 2) {
        const next = raw[k + 1] ?? 0;
        const pair = raw[k] + next;
        if (pair / total > 1e-6) taps.push(k + next / pair, pair / total, 0, 0);
    }
    return new Float32Array(taps);
}

// Only allocation capacities are rounded. Reduction and Gaussian variance
// use the exact covered pixels, including asymmetric fractional scales.
export function workTargetSize(have, width, height, capWidth, capHeight) {
    const needWidth = Math.min(capWidth, roundUp(width, 64));
    const needHeight = Math.min(capHeight, roundUp(height, 64));
    const limit = needWidth * needHeight * 4;
    if (have && have.width * have.height <= limit) {
        const grow = (held, required, bound) =>
            Math.min(held < required ? Math.max(required, 2 * held) : held, bound);
        const x = grow(have.width, needWidth, capWidth);
        const y = grow(have.height, needHeight, capHeight);
        if (x * y <= limit) return { width: x, height: y };
    }
    return { width: needWidth, height: needHeight };
}

export function groupBlurPlan(width, height, sigma, previous) {
    sigma = Math.min(sigma, 64);
    if (!(sigma > 0.05)) return null;
    if (previous?.width === width && previous.height === height && previous.sigma === sigma) {
        return previous;
    }
    const reduction = Math.max(1, Math.min(sigma / 3, 8));
    const rw = Math.ceil(width / reduction), rh = Math.ceil(height / reduction);
    const sx = width / rw, sy = height / rh;
    const tx = gaussianTaps(sigma, sx), ty = sx === sy ? tx : gaussianTaps(sigma, sy);
    const reduced = rw !== width || rh !== height;
    if (!reduced && tx.length === 4 && ty.length === 4) return null;
    return { width, height, sigma, rw, rh, sx, sy, tx, ty, reduced };
}
