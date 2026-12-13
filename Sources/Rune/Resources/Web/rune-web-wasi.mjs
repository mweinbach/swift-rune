// A console-only WASI Preview 1 host for Rune's standalone browser page.
// Each reactor (including a fallback attempt) gets its own memory and streams.
// Applications that need files or other descriptors can supply createWasi
// when mounting the reactor on their own page.
export function createRuneWasi(program = 'rune') {
    const BADF = 8, INVAL = 28, NOSYS = 52, SPIPE = 70;
    const name = new TextEncoder().encode(program + '\0');
    let memory;
    const bytes = (ptr, len) => new Uint8Array(memory.buffer, ptr >>> 0, len >>> 0);
    const view = () => new DataView(memory.buffer);
    const u32 = (ptr, n) => view().setUint32(ptr >>> 0, n, true);
    const u64 = (ptr, n) => view().setBigUint64(ptr >>> 0, BigInt(n), true);
    const closed = new Set();
    const valid = fd => fd >= 0 && fd <= 2 && !closed.has(fd);
    function output(log) {
        const decoder = new TextDecoder();
        let line = '';
        return chunk => {
            line += decoder.decode(chunk, {stream: chunk !== undefined});
            let end;
            while ((end = line.indexOf('\n')) !== -1) {
                log(line.slice(0, end));
                line = line.slice(end + 1);
            }
            if (line && (!chunk || line.length >= 8192)) {
                log(line);
                line = '';
            }
        };
    }
    const streams = [null, output(line => console.log(line)), output(line => console.error(line))];
    const badDescriptor = () => BADF;
    const unsupported = () => NOSYS;
    const noSeek = fd => valid(fd) ? SPIPE : BADF;
    const wasiImport = {
        args_sizes_get(count, size) { u32(count, 1); u32(size, name.length); return 0; },
        args_get(argv, buffer) { u32(argv, buffer); bytes(buffer, name.length).set(name); return 0; },
        environ_sizes_get(count, size) { u32(count, 0); u32(size, 0); return 0; },
        environ_get() { return 0; },
        clock_res_get(id, result) {
            if (id !== 0 && id !== 1) return INVAL;
            u64(result, id === 0 ? 1_000_000 : 1_000);
            return 0;
        },
        clock_time_get(id, precision, result) {
            if (id === 0) u64(result, BigInt(Date.now()) * 1_000_000n);
            else if (id === 1) u64(result, Math.floor(performance.now() * 1e6));
            else return INVAL;
            return 0;
        },
        random_get(ptr, length) {
            const dest = bytes(ptr, length);
            // Web Crypto caps each request at 64 KiB.
            for (let start = 0; start < dest.length; start += 65536) {
                crypto.getRandomValues(dest.subarray(start, start + 65536));
            }
            return 0;
        },
        fd_close(fd) {
            if (!valid(fd)) return BADF;
            streams[fd]?.();
            closed.add(fd);
            return 0;
        },
        fd_fdstat_get(fd, ptr) {
            if (!valid(fd)) return BADF;
            const stat = bytes(ptr, 24);
            stat.fill(0);
            stat[0] = 2; // Character device, no inherited rights.
            u64(ptr + 8, (1 << 21) | (fd === 0 ? 1 << 1 : 1 << 6)); // filestat_get and read/write
            return 0;
        },
        fd_filestat_get(fd, ptr) {
            if (!valid(fd)) return BADF;
            const stat = bytes(ptr, 64);
            stat.fill(0);
            stat[16] = 2;
            return 0;
        },
        fd_read(fd, vectors, count, read) {
            if (fd !== 0 || !valid(fd)) return BADF;
            u32(read, 0); // EOF
            return 0;
        },
        fd_write(fd, vectors, count, written) {
            if (!valid(fd) || !streams[fd]) return BADF;
            const data = view();
            let total = 0;
            for (let i = 0; i < count; i++) {
                const vec = (vectors >>> 0) + 8 * i;
                const length = data.getUint32(vec + 4, true);
                streams[fd](bytes(data.getUint32(vec, true), length));
                total += length;
            }
            u32(written, total);
            return 0;
        },
        fd_sync(fd) {
            if (!valid(fd)) return BADF;
            streams[fd]?.();
            return 0;
        },
        fd_prestat_get: badDescriptor, fd_prestat_dir_name: badDescriptor,
        fd_seek: noSeek, fd_tell: noSeek, fd_pread: noSeek, fd_pwrite: noSeek,
        fd_fdstat_set_flags: unsupported, fd_filestat_set_size: unsupported,
        fd_filestat_set_times: unsupported, fd_readdir: badDescriptor,
        path_create_directory: badDescriptor, path_filestat_get: badDescriptor,
        path_filestat_set_times: badDescriptor, path_link: badDescriptor,
        path_open: badDescriptor, path_readlink: badDescriptor, path_remove_directory: badDescriptor,
        path_rename: badDescriptor, path_symlink: badDescriptor, path_unlink_file: badDescriptor,
        poll_oneoff: unsupported,
        proc_exit(code) {
            streams[1]();
            streams[2]();
            throw new Error('Rune exited with status ' + code);
        }
    };
    return {
        wasiImport,
        initialize(instance) {
            memory = instance.exports.memory;
            instance.exports._initialize();
        }
    };
}
