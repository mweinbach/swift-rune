// Adapted from rune/src/platform/web/wasm_worker.test.mjs, MIT, copyright (c) 2026 Anomaly.
// Hand-assembled valid zero-import WebAssembly module:
// - exports memory (1 page), alloc_input(len) -> 16, run(len) -> len (XORs each byte with 0x20),
//   out_ptr() -> 16.
// - If input[0] === 0xff, executes `unreachable` to simulate a guest trap.
// - If input[0] === 0xfe, returns 4096 to simulate an output-cap violation.
export function buildEchoXorWasm() {
    // Minimal WAT equivalent compiled to standard wasm binary sections:
    // (module
    //   (memory (export "memory") 1)
    //   (func (export "alloc_input") (param i32) (result i32) (i32.const 16))
    //   (func (export "out_ptr") (result i32) (i32.const 16))
    //   (func (export "run") (param $len i32) (result i32)
    //     (local $i i32)
    //     (if (i32.gt_u (local.get $len) (i32.const 0))
    //       (then
    //         (if (i32.eq (i32.load8_u (i32.const 16)) (i32.const 0xff))
    //           (then (unreachable)))
    //         (if (i32.eq (i32.load8_u (i32.const 16)) (i32.const 0xfe))
    //           (then (return (i32.const 4096))))))
    //     (block $done
    //       (loop $lp
    //         (br_if $done (i32.ge_u (local.get $i) (local.get $len)))
    //         (i32.store8
    //           (i32.add (i32.const 16) (local.get $i))
    //           (i32.xor (i32.load8_u (i32.add (i32.const 16) (local.get $i))) (i32.const 0x20)))
    //         (local.set $i (i32.add (local.get $i) (i32.const 1)))
    //         (br $lp)))
    //     (local.get $len)))
    const leb = (n) => {
        const out = [];
        let v = n >>> 0;
        do {
            let b = v & 0x7f;
            v >>>= 7;
            if (v !== 0) b |= 0x80;
            out.push(b);
        } while (v !== 0);
        return out;
    };
    const str = (s) => [s.length, ...[...s].map((c) => c.charCodeAt(0))];
    const sec = (id, body) => [id, ...leb(body.length), ...body];

    const typeSec = sec(1, [
        2, // 2 types
        0x60, 1, 0x7f, 1, 0x7f, // type 0: (i32) -> i32
        0x60, 0, 1, 0x7f,       // type 1: () -> i32
    ]);
    const funcSec = sec(3, [3, 0, 1, 0]); // alloc_input:0, out_ptr:1, run:0
    const memSec = sec(5, [1, 0x00, 1]);  // 1 memory, min 1 page
    const expSec = sec(7, [
        4,
        ...str('memory'), 0x02, 0,
        ...str('alloc_input'), 0x00, 0,
        ...str('out_ptr'), 0x00, 1,
        ...str('run'), 0x00, 2,
    ]);

    const bodyAlloc = [0, 0x41, 16, 0x0b];
    const bodyOutPtr = [0, 0x41, 16, 0x0b];
    const bodyRun = [
        1, 1, 0x7f, // 1 local: i32 ($i)
        // if len > 0
        0x20, 0, 0x41, 0, 0x4b, 0x04, 0x40,
            // if mem[16] == 0xff -> unreachable
            0x41, 16, 0x2d, 0, 0, 0x41, ...leb(0xff), 0x46, 0x04, 0x40,
                0x00,
            0x0b,
            // if mem[16] == 0xfe -> return 4096
            0x41, 16, 0x2d, 0, 0, 0x41, ...leb(0xfe), 0x46, 0x04, 0x40,
                0x41, ...leb(4096), 0x0f,
            0x0b,
        0x0b,
        // block $done { loop $lp { ... } }
        0x02, 0x40,
            0x03, 0x40,
                0x20, 1, 0x20, 0, 0x4f, 0x0d, 1, // br_if $done ($i >= $len)
                0x41, 16, 0x20, 1, 0x6a,         // addr = 16 + $i
                0x41, 16, 0x20, 1, 0x6a, 0x2d, 0, 0, // load8_u(16 + $i)
                0x41, 0x20, 0x73,                // xor 0x20
                0x3a, 0, 0,                      // store8
                0x20, 1, 0x41, 1, 0x6a, 0x21, 1, // $i = $i + 1
                0x0c, 0,                         // br $lp
            0x0b,
        0x0b,
        0x20, 0, // return $len
        0x0b,
    ];
    const fnEntry = (b) => [...leb(b.length), ...b];
    const codeSec = sec(10, [3, ...fnEntry(bodyAlloc), ...fnEntry(bodyOutPtr), ...fnEntry(bodyRun)]);

    return new Uint8Array([
        0x00, 0x61, 0x73, 0x6d, 0x01, 0x00, 0x00, 0x00,
        ...typeSec, ...funcSec, ...memSec, ...expSec, ...codeSec,
    ]);
}
