// GPUTexture.destroy and GPUBuffer.destroy invalidate unsubmitted commands.
// A retirement waits for precisely the encoders open when ownership ended.
// Later encoders cannot extend its lifetime. No queue completion fence is
// needed because WebGPU retains already submitted work.
export class EncoderRetirements {
    #encoders = new WeakMap();
    #active = new Set();
    #dropped = new WeakSet();
    #parked = 0;

    get activeEncoders() { return this.#active.size; }
    get retiredCount() { return this.#parked; }

    track(encoder) {
        const prior = this.#encoders.get(encoder);
        if (prior) return prior.finish;
        const token = {waiting: [], finish: () => {
            if (this.#encoders.get(encoder) !== token) return;
            this.#encoders.delete(encoder);
            this.#active.delete(token);
            // Detach first so destroy callbacks can start new work.
            const ready = [];
            for (const item of token.waiting) {
                if (--item.users === 0) ready.push(item.resource);
            }
            token.waiting.length = 0;
            this.#parked -= ready.length;
            for (const resource of ready) resource.destroy();
        }};
        this.#active.add(token);
        this.#encoders.set(encoder, token);
        return token.finish;
    }

    retire(resource) {
        if (resource == null || this.#dropped.has(resource)) return;
        this.#dropped.add(resource);
        if (!this.#active.size) {
            resource.destroy();
            return;
        }
        const item = {resource, users: this.#active.size};
        ++this.#parked;
        for (const token of this.#active) token.waiting.push(item);
    }
}

const pool = new EncoderRetirements();

export function retireGPU(resource) { pool.retire(resource); }

// Call the returned guard immediately after queue.submit or on abandonment.
export function registerGuardedEncoder(encoder) { return pool.track(encoder); }
export const trackEncoder = registerGuardedEncoder;
