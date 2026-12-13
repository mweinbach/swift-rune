// Rust PsychoScript 4afd35dc. Run checked PSBC inside the same QuickJS
// context as Swift's source modules, with the same heap and interrupt budget.
// All external text enters through the JSON encoder. Operands are data,
// never interpolated JavaScript expressions or native bytecode.
import Foundation

extension PSBC.Program {
    func wrapper(name: String, lineOffset: UInt32) throws -> String {
        let encoder = JSONEncoder()
        func json<T: Encodable>(_ value: T) throws -> String {
            String(decoding: try encoder.encode(value), as: UTF8.self)
        }

        var body = try """
        "use strict";
        const file = \(json(name)), lineOffset = \(lineOffset);
        const strings = \(json(strings));
        const atoms = \(json(atoms)).map(i => strings[i]);
        const globals = \(json(globals));
        const constants = [\(constants.joined(separator: ","))];
        const templates = [\(templates.joined(separator: ","))];
        const functions = [
        """
        for proto in prototypes {
            let captures = proto.captures.map { (item: PSBC.Capture) -> Int64 in
                item.upvalue ? -1 - Int64(item.index) : Int64(item.index)
            }
            body += try """
            {name:atoms[\(proto.name)],params:\(proto.params),length:\(proto.length),
            locals:\(proto.locals),flags:\(proto.flags),kind:\(proto.kind),captures:\(json(captures)),
            positions:\(json(proto.positions)),code:[
            """
            // A fixed stride makes validated PCs directly addressable. Keep
            // operands unsigned until a signed operation consumes them.
            for ins in proto.code {
                body += "\(ins.op.rawValue),\(ins.a),\(ins.b),\(ins.c),"
            }
            body += "]},\n"
            guard body.utf8.count <= 16 * maxModuleBytes else {
                throw ScriptError.syntax("\(name): precompiled module exceeds program size limit")
            }
        }
        return body + "];\n" + Self.machine
    }

    // The switch tags below follow PSOpcode. Each invocation has independent
    // locals, operand and exception stacks. Only explicitly captured cells,
    // templates, globals and the caller's values can be shared by closures.
    private static let machine = #"""
    atoms[0] = Symbol.iterator;
    atoms[1] = Symbol.asyncIterator;
    atoms[2] = Symbol.toPrimitive;
    atoms[3] = Symbol.toStringTag;
    const uninitialized = Symbol();
    const metadata = new WeakMap();
    const define = Object.defineProperty;
    const apply = Reflect.apply;
    const construct = Reflect.construct;
    const getProto = Object.getPrototypeOf;
    const setProto = Object.setPrototypeOf;
    const global = globalThis;

    function template(cooked, raw) {
        return Object.freeze(Object.defineProperty(cooked, "raw", {value:Object.freeze(raw)}));
    }
    function isObject(v) {
        return v !== null && (typeof v === "object" || typeof v === "function");
    }
    function object(v) {
        if (!isObject(v)) throw new TypeError("Expected an object");
        return v;
    }
    function requireValue(v) {
        if (v == null) throw new TypeError("Cannot access a property of " + v);
        return v;
    }
    function checked(v, name) {
        if (v === uninitialized) throw new ReferenceError("Cannot access '" + name + "' before initialization");
        return v;
    }
    function key(v) {
        if (typeof v === "string" || typeof v === "symbol") return v;
        return Reflect.ownKeys({[v]:0})[0];
    }
    function setName(fn, name, prefix = "") {
        if (typeof name === "symbol") name = name.description == null ? "" : "[" + name.description + "]";
        define(fn, "name", {value:prefix + name, configurable:true});
        return fn;
    }
    function data(obj, name, value, enumerable = true) {
        define(obj, name, {value, writable:true, enumerable, configurable:true});
    }
    function accessor(obj, name, fn, setter, enumerable = true) {
        define(obj, name, {[setter ? "set" : "get"]:fn, enumerable, configurable:true});
    }
    function copy(obj, source, excluding) {
        if (source == null) return obj;
        for (const k of Reflect.ownKeys(Object(source))) {
            if (!excluding?.has(k) && Object.getOwnPropertyDescriptor(source, k)?.enumerable) {
                data(obj, k, source[k]);
            }
        }
        return obj;
    }
    function math(op, x, y) {
        switch (op) {
        case 0: return x + y;
        case 1: return x - y;
        case 2: return x * y;
        case 3: return x / y;
        case 4: return x % y;
        case 5: return x < y;
        case 6: return x <= y;
        case 7: return x > y;
        case 8: return x >= y;
        case 9: return x === y;
        case 10: return x !== y;
        }
    }

    // Adapt synchronous iterators for for-await and delegated async yields.
    function open(value, asynchronous) {
        const asyncMethod = asynchronous && value[Symbol.asyncIterator];
        if (asyncMethod != null && asynchronous) return object(apply(asyncMethod, value, []));
        const it = object(apply(value[Symbol.iterator], value, []));
        if (!asynchronous) return it;
        const wrapper = {};
        for (const k of ["next", "throw", "return"]) {
            if (it[k] != null) wrapper[k] = async (...args) => {
                const result = object(apply(it[k], it, args));
                return {done:!!result.done, value:await result.value};
            };
        }
        return wrapper;
    }
    function* keys(source) { for (const k in source) yield k; }
    function displayError(error, f, pc) {
        // Preserve the user-level call frames of a stripped asset. Source
        // positions are byte offsets because the source lines were removed.
        if (!(error instanceof Error)) return;
        try {
            const location = file + ":" + (1 + lineOffset) + ":" + (1 + f.positions[pc]);
            const frame = "\n    at " + (f.name || "<anonymous>") + " (" + location + ")";
            if (typeof error.stack === "string" && error.stack.includes("    at execute (")) {
                error.stack = error.stack.replace(
                    /\n    at execute \([^\n]*\)(?:\n    at invoke \([^\n]*\)\n    at [^\n]*)?/,
                    () => frame
                );
            }
        } catch {}
    }

    function* execute(fn, receiver, newTarget, args) {
        const meta = metadata.get(fn);
        const {f, up} = meta, code = f.code;
        const l = new Array(f.locals).fill(undefined);
        for (let i = 0; i < f.params; ++i) l[i] = args[i];
        const s = [], handlers = [];
        const top = () => s[s.length - 1];
        const take = n => {
            if (n > s.length) throw new Error("Invalid operand stack");
            return s.splice(s.length - n, n);
        };
        let pc = 0;
        while (pc < code.length / 4) {
            const offset = 4 * pc++;
            const op = code[offset], a = code[offset+1], b = code[offset+2], c = code[offset+3];
            let x, y, z, w;
            try {
                // QuickJS executes switch comparisons in source order. Keep
                // hot loop instructions cheap even in unoptimized WASI builds.
                if (op < 14) switch (op) {
                case 0: break;
                case 1: s.pop(); break;
                case 2: s.push(top()); break;
                case 3: s.push(s[s.length - 2], top()); break;
                case 4: y=s.pop(); x=s.pop(); s.push(y,x); break;
                case 5: z=s.pop(); y=s.pop(); x=s.pop(); s.push(z,x,y); break;
                case 6: z=s.pop(); y=s.pop(); x=s.pop(); s.push(y,z,x); break;
                case 7: s.push(undefined); break;
                case 8: s.push(null); break;
                case 9: s.push(true); break;
                case 10: s.push(false); break;
                case 11: s.push(uninitialized); break;
                case 12: s.push(a | 0); break;
                case 13: s.push(constants[a]); break;
                } else if (op < 25) switch (op) {
                // Lexical slots and captured cells.
                case 14: s.push(l[a]); break;
                case 15: s.push(l[a],l[b]); break;
                case 16: l[a]=s.pop(); break;
                case 17: s.push(checked(l[a], atoms[b])); break;
                case 18: l[a]={value:uninitialized}; break;
                case 19: s.push(l[a].value); break;
                case 20: s.push(checked(l[a].value, atoms[b])); break;
                case 21: l[a].value=s.pop(); break;
                case 22: s.push(up[a].value); break;
                case 23: s.push(checked(up[a].value, atoms[b])); break;
                case 24: up[a].value=s.pop(); break;
                } else if (op < 37) switch (op) {
                case 25:
                    x=atoms[globals[a]];
                    if (!(x in global)) throw new ReferenceError("Unknown identifier '" + x + "'.");
                    s.push(global[x]);
                    break;
                case 26: s.push(typeof global[atoms[globals[a]]]); break;
                case 27: throw new TypeError("Cannot assign to constant '" + atoms[a] + "'.");
                case 28: throw new ReferenceError("Unknown identifier '" + atoms[a] + "'.");
                case 29: throw new TypeError(constants[a]);
                case 30: throw new SyntaxError("Unsupported syntax: " + constants[a]);
                case 31: throw new SyntaxError(constants[a]);
                case 32: throw new RangeError(constants[a]);
                case 33: s.push(receiver); break;
                case 34: s.push(fn); break;
                case 35: s.push((function(){ return arguments; })(...args)); break;
                case 36: s.push(args.slice(f.params)); break;
                } else if (op < 49) switch (op) {
                // Property access and assignment. Assignment expressions keep
                // the value. The statement-only variants discard it.
                case 37: case 45: case 47: s.push(s.pop()[atoms[a]]); break;
                case 38: y=s.pop(); x=s.pop(); x[atoms[a]]=y; s.push(y); break;
                case 39: case 46: y=s.pop(); x=s.pop(); s.push(x[y]); break;
                case 40: s.push(l[b][a ? l[c]+a : l[c]]); break;
                case 41: case 42:
                    z=s.pop(); y=s.pop(); x=s.pop(); x[y]=z;
                    if (op === 41) s.push(z);
                    break;
                case 43: s.push(requireValue(l[b]),key(a ? l[c]+a : l[c])); break;
                case 44: l[b][a ? l[c]+a : l[c]]=s.pop(); break;
                case 48: y=s.pop(); requireValue(top()); s.push(key(y)); break;
                } else if (op < 59) switch (op) {
                case 49: x=s.pop(); s.push(x[atoms[a]],x); break;
                case 50: x=s.pop(); s.push(delete x[atoms[a]]); break;
                case 51: y=s.pop(); x=s.pop(); s.push(delete x[y]); break;
                case 52: y=s.pop(); x=s.pop(); s.push(x in y); break;
                case 53: y=s.pop(); x=s.pop(); s.push(x instanceof y); break;
                case 54: y=s.pop(); data(top(),atoms[a],y); break;
                case 55: z=s.pop(); y=s.pop(); data(top(),y,z); break;
                case 56: y=s.pop(); accessor(top(),atoms[a],y,b); break;
                case 57: z=s.pop(); y=s.pop(); accessor(top(),y,z,a); break;
                case 58: setName(top(),s[s.length-2],["","get ","set "][a]); break;
                } else if (op < 73) switch (op) {
                // Class construction, home objects and super property operations.
                case 59:
                    x=s.pop();
                    if (a) {
                        y=s.pop();
                        if (typeof y !== "function") throw new TypeError("Invalid class parent");
                        setProto(x,y);
                        setProto(x.prototype,y.prototype);
                    }
                    metadata.get(x).home=x.prototype;
                    define(x,"prototype",{writable:false});
                    s.push(x,x.prototype);
                    break;
                case 60:
                    z=s.pop(); y=b & 2 ? key(s.pop()) : atoms[a]; x=b & 1 ? s[s.length-2] : top();
                    metadata.get(z).home=x;
                    if (b & 2) setName(z,y,b & 4 ? "get " : b & 8 ? "set " : "");
                    if (b & 12) accessor(x,y,z,b & 8,false);
                    else data(x,y,z,false);
                    break;
                case 61:
                    y=s.pop(); metadata.get(y).home=top();
                    metadata.get(s[s.length-2]).fields=y;
                    break;
                case 62:
                    x=s.pop();
                    s.push(meta.fields ? apply(meta.fields,x,[]) : undefined);
                    break;
                case 63:
                    y=s.pop(); x=s.pop(); metadata.get(y).home=x;
                    s.push(apply(y,x,[]));
                    break;
                case 64:
                    x=a === 0xffffffff ? s.pop() : take(a);
                    s.push(construct(getProto(fn),x,l[b] || newTarget));
                    break;
                case 65:
                    if (s.pop() !== uninitialized) throw new ReferenceError("super() was already called");
                    break;
                case 66:
                    z=b & 2 ? s.pop() : atoms[a]; y=s.pop(); x=s.pop();
                    s.push(Reflect.get(getProto(x),z,y));
                    if (b & 1) s.push(y);
                    break;
                case 67:
                    w=s.pop(); z=b & 2 ? s.pop() : atoms[a]; y=s.pop(); x=s.pop();
                    if (!Reflect.set(getProto(x),z,w,y)) throw new TypeError("Cannot set super property");
                    s.push(w);
                    break;
                case 68: throw new ReferenceError(constants[a]);
                case 69: metadata.get(top()).home=s[s.length-1-a]; break;
                case 70: s.push(meta.home); break;
                case 71:
                    y=s.pop(); x=s.pop();
                    if (isObject(x)) s.push(x);
                    else {
                        if (a && x !== undefined) throw new TypeError("Invalid derived constructor return");
                        s.push(checked(y,"this"));
                    }
                    break;
                case 72: z=s.pop(); y=b ? s.pop() : atoms[a]; data(top(),y,z); break;
                } else if (op < 81) switch (op) {
                case 73: s.push({}); break;
                case 74: s.push(take(a)); break;
                case 75:
                    y=s.pop();
                    if (y === uninitialized) ++top().length;
                    else top().push(y);
                    break;
                case 76: y=s.pop(); for (x of y) top().push(x); break;
                case 77: y=s.pop(); copy(top(),y); break;
                case 78: y=new Set(take(a)); x=s.pop(); s.push(copy({},requireValue(x),y)); break;
                case 79: requireValue(top()); break;
                case 80: s.push(key(s.pop())); break;
                } else if (op < 101) switch (op) {
                // The operands were evaluated left to right. Keep this order
                // for coercion and for compound operations on BigInts.
                case 81: y=s.pop(); s.push(s.pop()+y); break;
                case 82: y=s.pop(); s.push(s.pop()-y); break;
                case 83: y=s.pop(); s.push(s.pop()*y); break;
                case 84: y=s.pop(); s.push(s.pop()/y); break;
                case 85: y=s.pop(); s.push(s.pop()%y); break;
                case 86: y=s.pop(); s.push(s.pop()**y); break;
                case 87: y=s.pop(); s.push(s.pop()&y); break;
                case 88: y=s.pop(); s.push(s.pop()|y); break;
                case 89: y=s.pop(); s.push(s.pop()^y); break;
                case 90: y=s.pop(); s.push(s.pop()<<y); break;
                case 91: y=s.pop(); s.push(s.pop()>>y); break;
                case 92: y=s.pop(); s.push(s.pop()>>>y); break;
                case 93: y=s.pop(); s.push(s.pop()==y); break;
                case 94: y=s.pop(); s.push(s.pop()!=y); break;
                case 95: y=s.pop(); s.push(s.pop()===y); break;
                case 96: y=s.pop(); s.push(s.pop()!==y); break;
                case 97: y=s.pop(); s.push(s.pop()<y); break;
                case 98: y=s.pop(); s.push(s.pop()<=y); break;
                case 99: y=s.pop(); s.push(s.pop()>y); break;
                case 100: y=s.pop(); s.push(s.pop()>=y); break;
                } else if (op < 115) switch (op) {
                case 101: s.push(math(a,s.pop(),b | 0)); break;
                case 102: s.push(math(a,l[b],l[c])); break;
                case 103: s.push(math(a,s.pop(),l[b])); break;
                case 104: s.push(math(a,l[b],s.pop())); break;
                case 105: s.push(-s.pop()); break;
                case 106: s.push(+s.pop()); break;
                case 107: x=s.pop(); s.push(x++); break;
                case 108: s.push(!s.pop()); break;
                case 109: s.push(~s.pop()); break;
                case 110: s.push(typeof s.pop()); break;
                case 111: y=s.pop(); s.push(new RegExp(s.pop(),y)); break;
                case 112: x=s.pop(); s.push(++x); break;
                case 113: x=s.pop(); s.push(--x); break;
                case 114: s.push(String(s.pop())); break;
                } else if (op < 122) switch (op) {
                case 115: s.push(take(a).join("")); break;
                case 116: s.push(templates[a]); break;
                case 117: l[a]+=s.pop(); break;
                case 118: l[a]+=b | 0; break;
                case 119: l[a]-=b | 0; break;
                case 120: ++l[a]; break;
                case 121: --l[a]; break;
                } else if (op < 135) switch (op) {
                case 122: pc=a; break;
                case 123: if (!s.pop()) pc=a; break;
                case 124: if (s.pop()) pc=a; break;
                case 125: y=s.pop(); if (!math(a,s.pop(),y)) pc=b; break;
                case 126: if (!math(a,s.pop(),b | 0)) pc=c; break;
                case 127: if (!(l[a & 65535] < l[a >>> 16])) pc=b; break;
                case 128: if (!(l[a & 65535] <= l[a >>> 16])) pc=b; break;
                case 129: if (!top()) pc=a; else s.pop(); break;
                case 130: if (top()) pc=a; else s.pop(); break;
                case 131: if (top() != null) pc=a; else s.pop(); break;
                case 132: if (top() !== undefined) pc=a; break;
                case 133: if (top() == null) { s.pop(); s.push(undefined); pc=a; } break;
                case 134: if (s[s.length-2] == null) { take(2); s.push(undefined); pc=a; } break;
                } else if (op < 150) switch (op) {
                case 135:
                    x=functions[a];
                    s.push(closure(x,x.captures.map(i => i < 0 ? up[-1-i] : l[i]),receiver,meta.home));
                    break;
                case 136: case 137:
                    z=op === 136 ? take(a) : s.pop(); y=s.pop(); x=s.pop();
                    s.push(apply(x,y,z));
                    break;
                case 138: case 139:
                    y=op === 138 ? take(a) : s.pop();
                    s.pop(); // The same receiver slot as a call, always undefined for new.
                    x=s.pop();
                    s.push(construct(x,y));
                    break;
                case 140: return s.pop();
                case 141: break;
                case 142: s.push(yield {awaiting:true, value:s.pop()}); break;
                case 143: case 144: case 145:
                    x=yield {awaiting:false, value:s.pop()};
                    if (x.mode === "throw") {
                        if (op !== 145) throw x.value;
                        ++pc;
                        s.push(x.value);
                    } else if (x.mode === "return") {
                        s.push(x.value);
                    } else {
                        if (op !== 144) s.push(x.value);
                        pc=a;
                    }
                    break;
                case 146: throw s.pop();
                case 147: case 148: handlers.push([a,s.length]); break;
                case 149: handlers.pop(); break;
                } else if (op < 163) switch (op) {
                // An iterator owns a pair of local slots, the iterator object
                // and its initially observed next method.
                case 150: case 154: case 161:
                    x=op === 161 ? keys(s.pop()) : open(s.pop(),op === 154);
                    l[a]=x; l[a+1]=x.next;
                    break;
                case 151: case 157:
                    x=l[a];
                    y=x == null ? {done:true} : object(apply(l[a+1],x,[]));
                    if (y.done) {
                        l[a]=undefined;
                        if (op === 151) pc=b;
                        else s.push(undefined);
                    } else s.push(y.value);
                    break;
                case 152:
                    x=l[a]; y=b & 3;
                    z=y === 0 ? l[a+1] : y === 1 ? x.throw : x.return;
                    if (z == null && y !== 0) { pc=c; break; }
                    w=s.pop();
                    s.push(apply(z,x,b & 8 ? [] : [w]));
                    break;
                case 153:
                    x=object(s.pop());
                    if (x.done) pc=a;
                    s.push(x.value);
                    break;
                case 155:
                    x=l[a]; l[a]=undefined;
                    if (x?.return == null) pc=b;
                    else s.push(apply(x.return,x,[]));
                    break;
                case 156: object(top()); break;
                case 158:
                    x=l[a]; y=[];
                    if (x != null) {
                        for (;;) {
                            z=object(apply(l[a+1],x,[]));
                            if (z.done) break;
                            y.push(z.value);
                        }
                        l[a]=undefined;
                    }
                    s.push(y);
                    break;
                case 159: case 160:
                    x=l[a]; l[a]=undefined;
                    try {
                        y=x?.return;
                        if (y != null) object(apply(y,x,[]));
                    } catch (e) { if (op === 159) throw e; }
                    break;

                // Fused local loads, arithmetic and counted loops.
                case 162:
                    x=b & 255; y=l[b >>> 16];
                    if (a < 4) l[x]=math(a,y,l[c]);
                    else if (a === 4) {
                        z=l[c & 65535]; w=c >>> 16;
                        l[x]=y[w ? z+w : z];
                    } else if (a === 7) l[x]=(c | 0)-y;
                    else l[x]=math(a <= 6 ? a-5 : a-6,y,c | 0);
                    break;
                } else switch (op) {
                case 163: s.push(l[a][atoms[b]]); break;
                case 164: s.push(s.pop()+(a | 0)); break;
                case 165: s.push(s.pop()-(a | 0)); break;
                case 166: s.push(s.pop()*(a | 0)); break;
                case 167: s.push(s.pop()/(a | 0)); break;
                case 168: s.push(l[a]+l[b]*l[c]); break;
                case 169: s.push(l[a]*l[b]+l[c]); break;
                case 170: s.push(l[a]-l[b]*l[c]); break;
                case 171: s.push(l[a]*l[b]-l[c]); break;
                case 172: s.push(l[a & 65535]*l[a >>> 16]+l[b & 65535]*l[b >>> 16]); break;
                case 173: case 174:
                    x=++l[a & 65535]; y=l[a >>> 16];
                    if (op === 173 ? x < y : x <= y) pc=b;
                    break;
                default: throw new Error("Unknown PSBC opcode");
                }
            } catch (error) {
                displayError(error,f,pc-1);
                if (handlers.length === 0) throw error;
                const h = handlers.pop();
                pc=h[0];
                s.length=h[1];
                s.push(error);
            }
        }
        throw new Error("Unexpected end of PSBC program");
    }

    // Only the native Promise job queue may resume an await. Synchronous
    // calls do not introduce jobs, including require() and host UI callbacks.
    function finish(result) {
        if (!result.done) throw new TypeError("Unexpected suspension in synchronous function");
        return result.value;
    }
    async function settle(machine, result) {
        while (!result.done && result.value.awaiting) {
            let value;
            try { value = await result.value.value; }
            catch (error) { result=machine.throw(error); continue; }
            result=machine.next(value);
        }
        return result;
    }
    function generator(machine, asynchronous) {
        let started = false, closed = false, running = false;
        function step(mode,value) {
            if (running) throw new TypeError("Generator is already running");
            if (closed || (!started && mode !== "next")) {
                closed=true;
                if (mode === "throw") throw value;
                return {done:true,value:mode === "return" ? value : undefined};
            }
            started=true;
            running=true;
            try { return machine.next({mode,value}); }
            catch (error) { running=false; closed=true; throw error; }
        }
        function result(r) {
            running=false;
            closed=r.done;
            return {value:r.done ? r.value : r.value.value,done:r.done};
        }
        let queue;
        function perform(mode,value) {
            if (!asynchronous) return result(step(mode,value));
            const invoke=async () => {
                try {
                    const r=result(await settle(machine,step(mode,value)));
                    return {value:await r.value,done:r.done};
                } catch (error) { closed=true; running=false; throw error; }
            };
            queue=queue ? queue.then(invoke,invoke) : invoke();
            return queue;
        }
        return {
            next(v) { return perform("next",v); },
            return(v) { return perform("return",v); },
            throw(e) { return perform("throw",e); },
            [asynchronous ? Symbol.asyncIterator : Symbol.iterator]() { return this; }
        };
    }

    function closure(f, up, lexicalThis, home) {
        let fn;
        function invoke(receiver, target, args) {
            if (f.kind !== 0 && !target) throw new TypeError("Class constructor requires new");
            if (target && (f.flags & 7)) throw new TypeError("Function is not a constructor");
            const machine=execute(fn,f.kind === 2 ? target : receiver,target,args);
            if (f.flags & 2) return generator(machine,!!(f.flags & 1));
            if (f.flags & 1) return (async () => finish(await settle(machine,machine.next())))();
            return finish(machine.next());
        }
        fn=f.flags & 4
            ? (...args) => invoke(lexicalThis,undefined,args)
            : function(...args) { return invoke(this,new.target,args); };
        metadata.set(fn,{f,up,home});
        define(fn,"length",{value:f.length,configurable:true});
        return setName(fn,f.name);
    }

    return closure(functions[0],[],undefined,undefined)();
    """#
}
