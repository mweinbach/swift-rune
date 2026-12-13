// PsychoScript compiler.rs and module_bytes.rs (PSBC v3). Like transform.js,
// this runs only in the isolated parser context. Never execute the input or
// deserialize a native VM image. Opcode and builtin numbering come from Swift.
(function (parse) {
  "use strict";

  // Babel offsets count UTF-16 code units, PSBC offsets count UTF-8 bytes.
  // QuickJS has no TextEncoder. Use the same walk for spans and wire strings.
  function utf8(text, writer, positions) {
    let size = 0;
    for (let i = 0; i < text.length; ++i) {
      if (positions) positions[i] = size;
      const c = text.codePointAt(i);
      if (c < 128) {
        if (writer) writer.byte(c);
        ++size;
      } else if (c < 2048) {
        if (writer) {
          writer.byte(192 | (c >> 6));
          writer.byte(128 | (c & 63));
        }
        size += 2;
      } else {
        if (c > 65535) {
          ++i;
          if (positions) positions[i] = size;
          if (writer) {
            writer.byte(240 | (c >> 18));
            writer.byte(128 | ((c >> 12) & 63));
          }
          size += 4;
        } else {
          if (c >= 0xd800 && c <= 0xdfff) throw new SyntaxError("unpaired surrogate in PSBC string");
          if (writer) writer.byte(224 | (c >> 12));
          size += 3;
        }
        if (writer) {
          writer.byte(128 | ((c >> 6) & 63));
          writer.byte(128 | (c & 63));
        }
      }
    }
    if (positions) positions[text.length] = size;
    return size;
  }

  class Writer {
    constructor() {
      this.bytes = new Uint8Array(1024);
      this.size = 0;
      this.float = new DataView(new ArrayBuffer(8));
    }
    byte(value) {
      if (this.size === this.bytes.length) {
        if (this.size >= 16 << 20) throw new RangeError("PSBC payload too large");
        const next = new Uint8Array(this.size * 2);
        next.set(this.bytes);
        this.bytes = next;
      }
      this.bytes[this.size++] = value;
    }
    uint(n) {
      if (n !== (n >>> 0)) throw new RangeError("invalid PSBC index");
      while (n >= 128) {
        this.byte((n & 127) | 128);
        n >>>= 7;
      }
      this.byte(n);
    }
    int(n) { this.uint(((n << 1) ^ (n >> 31)) >>> 0); }
    string(value) {
      this.uint(utf8(value));
      utf8(value, this);
    }
    array(values, encode) {
      this.uint(values.length);
      for (const item of values) encode(item);
    }
    literal(value, strings) {
      switch (typeof value) {
        case "bigint": this.byte(0); break; // Separate magnitude table.
        case "number":
          this.byte(4);
          this.float.setFloat64(0, value, true);
          for (let i = 0; i < 8; ++i) this.byte(this.float.getUint8(i));
          break;
        case "string": this.byte(5); this.uint(strings.get(value)); break;
        default: throw new SyntaxError("invalid PSBC literal");
      }
    }
    bigint(n) {
      if (!n) return this.byte(0);
      this.byte(n < 0n ? 2 : 1);
      const hex = (n < 0n ? -n : n).toString(16);
      this.uint(Math.ceil(hex.length / 2));
      for (let i = hex.length; i > 0; i -= 2)
        this.byte(parseInt(hex.slice(Math.max(0, i - 2), i), 16));
    }
    prototype(fn, positions, operations) {
      this.uint(fn.name);
      this.uint(fn.params);
      this.uint(fn.length);
      this.uint(fn.locals);
      this.byte(fn.flags);
      this.byte(fn.kind);
      const span = positions && fn.node && !(fn.flags & 128);
      this.byte(!!span);
      if (span) {
        this.uint(positions[fn.node.start]);
        this.uint(positions[fn.node.end]);
      }
      this.array(fn.captures, binding => {
        this.byte(binding.up);
        this.uint(binding.index);
      });
      this.array(fn.code, ins => {
        const op = operations.get(ins.op);
        if (!op || ins.args.length !== op.operands.length)
          throw new SyntaxError("invalid PSBC instruction " + ins.op);
        this.byte(op.tag);
        for (let i = 0; i < ins.args.length; ++i) {
          const value = ins.args[i];
          switch (op.operands[i]) {
            case "s": this.int(value); break;
            case "u": this.uint(value); break;
            case "b": this.byte(value); break;
          }
        }
      });
      let last = 0;
      for (const ins of fn.code) {
        const pos = positions ? positions[ins.start] : 0;
        this.int(pos - last);
        last = pos;
      }
      this.uint(0); // Optional callee labels.
      this.uint(0); // Optional property lookup spans.
    }
    program(p, path, source, strip, operations) {
      this.string(path);
      this.string(strip ? "" : source);
      this.byte(strip ? 4 : 0);
      this.string(p.strings.join(""));
      this.array(p.strings, text => this.uint(utf8(text)));
      this.array(p.atoms, id => this.uint(id));
      this.byte(p.namesConstructor);
      this.array(p.literals, value => this.literal(value, p.stringIDs));
      this.array(p.bigints, index => {
        this.uint(index);
        this.bigint(p.literals[index]);
      });
      this.array(p.globals, atom => this.uint(atom));
      this.array(p.templates, site => {
        this.array(site, part => {
          this.byte(part.cooked != null);
          if (part.cooked != null) this.uint(part.cooked);
        });
        this.array(site, part => this.uint(part.raw));
      });
      const positions = strip ? null : new Uint32Array(source.length + 1);
      if (positions) utf8(source, null, positions);
      this.array(p.functions, fn => this.prototype(fn, positions, operations));
      return this.bytes.buffer.slice(0, this.size);
    }
  }

  class Program {
    constructor(schema) {
      this.strings = [];
      this.stringIDs = new Map(schema.strings.map((s, i) => [s, i]));
      this.stringBase = schema.strings.length;
      this.atoms = [];
      this.atomIDs = new Map();
      // Symbol atoms are distinct from strings with the same spelling.
      for (let i = 4; i < schema.atoms.length; ++i)
        this.atomIDs.set(schema.strings[schema.atoms[i]], i);
      this.atomBase = schema.atoms.length;
      this.namesConstructor = false;
      this.literals = [];
      this.literalIDs = new Map();
      this.bigints = [];
      this.globals = [];
      this.globalIDs = new Map();
      this.templates = [];
      this.functions = [];
    }
    string(s) {
      if (!this.stringIDs.has(s)) this.stringIDs.set(s, this.stringBase + this.strings.push(s) - 1);
      return this.stringIDs.get(s);
    }
    atom(s) {
      if (s === "constructor") this.namesConstructor = true;
      if (!this.atomIDs.has(s)) this.atomIDs.set(s, this.atomBase + this.atoms.push(this.string(s)) - 1);
      return this.atomIDs.get(s);
    }
    literal(value) {
      if (!this.literalIDs.has(value)) {
        if (typeof value === "string") this.string(value);
        if (typeof value === "bigint") this.bigints.push(this.literals.length);
        this.literalIDs.set(value, this.literals.push(value) - 1);
      }
      return this.literalIDs.get(value);
    }
    global(name) {
      if (!this.globalIDs.has(name)) this.globalIDs.set(name, this.globals.push(this.atom(name)) - 1);
      return this.globalIDs.get(name);
    }
    template(quasis) {
      return this.templates.push(quasis.map(({value}) => ({
        cooked: value.cooked == null ? null : this.string(value.cooked), raw: this.string(value.raw)
      }))) - 1;
    }
  }

  const binary = new Map(Object.entries({
    "+":"add", "-":"sub", "*":"mul", "/":"div", "%":"mod", "**":"pow",
    "&":"bitAnd", "|":"bitOr", "^":"bitXor", "<<":"shl", ">>":"shr", ">>>":"uShr",
    "==":"eq", "!=":"ne", "===":"strictEq", "!==":"strictNe",
    "<":"lt", "<=":"le", ">":"gt", ">=":"ge", "in":"contains", "instanceof":"instanceOf"
  }));
  const logical = new Map([["&&","jumpIfFalseKeep"], ["||","jumpIfTrueKeep"], ["??","jumpIfNotNullishKeep"]]);
  const unary = new Map([["-","neg"], ["+","toNumber"], ["!","not"], ["~","bitNot"], ["typeof","typeof"]]);
  function anonymous(n) {
    return n.type === "ArrowFunctionExpression"
      || ((n.type === "FunctionExpression" || n.type === "ClassExpression") && !n.id);
  }
  function member(n) { return n.type === "MemberExpression" || n.type === "OptionalMemberExpression"; }
  function chain(n) { return n.type === "OptionalMemberExpression" || n.type === "OptionalCallExpression"; }
  function keyName(node) {
    if (node.type === "PrivateName") unsupported(node);
    return node.type === "Identifier" ? node.name : String(node.value);
  }
  function patternName(node) { return node.type === "Identifier" ? node.name : ""; }
  function unsupported(node) {
    throw new SyntaxError("unsupported PSBC syntax " + node.type + " at " + node.loc.start.line + ":" + node.loc.start.column);
  }

  // Each lexical binding has a distinct cell. Instructions that mutate raw
  // locals are reserved for argument slots and temporaries. PSBC validates
  // this distinction even when a closure is several scopes away.
  class FunctionCompiler {
    constructor(program, parent, node, hint, kind = 0, implicit = false) {
      this.p = program;
      this.parent = parent;
      this.node = node;
      this.index = program.functions.push(this) - 1;
      this.name = program.atom(node?.id?.name ?? hint);
      this.start = node?.start ?? 0;
      this.flags = !parent ? 16 : (node.async ? 1 : 0) | (node.generator ? 2 : 0)
        | (node.type === "ArrowFunctionExpression" ? 4 : 0) | (implicit ? 128 : 0);
      this.kind = kind;
      this.captures = [];
      this.upvalues = new Map();
      this.scopes = [];
      this.code = [];
      this.targets = [];
      this.guards = [];
      const args = node?.params ?? [];
      const length = args.findIndex(a => a.type === "RestElement" || a.type === "AssignmentPattern");
      this.length = length < 0 ? args.length : length;
      this.params = args.length - (args[args.length - 1]?.type === "RestElement" ? 1 : 0);
      this.locals = this.params;
    }
    local(count = 1) {
      this.locals += count;
      if (this.locals > 65535) throw new SyntaxError("too many locals");
      return this.locals - count;
    }
    emit(op, ...args) {
      const ins = {op, args, start:this.start};
      this.code.push(ins);
      return ins;
    }
    jump(op = "jump", ...args) {
      const ins = this.emit(op, ...args, 0);
      ins.branch = true;
      return ins;
    }
    back(target, op = "jump") { this.jump(op).args[0] = target; }
    patch(ins) { ins.args[ins.op === "delegateResult" ? 0 : ins.args.length - 1] = this.code.length; }
    push(value) {
      if (typeof value === "number" && value === (value | 0)) this.emit("int", value);
      else this.emit("const", this.p.literal(value));
    }
    scope() {
      const scope = new Map();
      this.scopes.push(scope);
      return scope;
    }
    declare(name, kind) {
      const scope = this.scopes[this.scopes.length - 1];
      if (scope.has(name)) return scope.get(name);
      const binding = {index:this.local(), up:false, name, kind};
      scope.set(name, binding);
      this.emit("newCell", binding.index);
      if (kind === "var") {
        // A function with parameter expressions has a separate body scope.
        // A redeclared parameter starts with its already-evaluated value.
        const param = scope === this.bodyScope && this.parameterScope.get(name);
        if (param) {
          if (param.kind === "arguments") this.usesArguments = true;
          this.emit("getCell", param.index);
        } else this.emit("undef");
        this.emit("setCell", binding.index);
      }
      return binding;
    }
    pattern(node, kind) {
      switch (node.type) {
        case "Identifier": this.declare(node.name, kind); break;
        case "AssignmentPattern": this.pattern(node.left, kind); break;
        case "RestElement": this.pattern(node.argument, kind); break;
        case "ArrayPattern":
          for (const item of node.elements) if (item) this.pattern(item, kind);
          break;
        case "ObjectPattern":
          for (const item of node.properties) this.pattern(item.value ?? item.argument, kind);
          break;
        default: unsupported(node);
      }
    }
    // Capture each parent cell once. An intermediate function must forward
    // captures even when it never reads them itself.
    lookup(name) {
      for (let i = this.scopes.length - 1; i >= 0; --i) {
        const found = this.scopes[i].get(name);
        if (found) {
          if (found.kind === "arguments") this.usesArguments = true;
          return found;
        }
      }
      if (name === "this" && !(this.flags & 4)) return null;
      if (!this.parent) return null;
      const binding = this.parent.lookup(name);
      if (!binding) return null;
      if (!this.upvalues.has(binding)) {
        const index = this.captures.push(binding) - 1;
        this.upvalues.set(binding, {index, up:true, name, kind:binding.kind});
      }
      return this.upvalues.get(binding);
    }
    read(name) {
      const binding = this.lookup(name);
      if (binding) this.emit(binding.up ? "getUpvalChk" : "getCellChk", binding.index, this.p.atom(name));
      else if (name === "this") this.emit("this");
      else if (name === "undefined") this.emit("undef");
      else this.emit("getGlobal", this.p.global(name));
    }
    store(name, init) {
      const binding = this.lookup(name);
      if (!binding) return this.emit("throwRef", this.p.atom(name));
      if (!init) {
        this.read(name); // Check TDZ even on a simple assignment.
        this.emit("pop");
        if (binding.kind === "const") return this.emit("throwConst", this.p.atom(name));
      }
      this.emit(binding.up ? "setUpval" : "setCell", binding.index);
    }
    vars(n) {
      if (!n) return;
      switch (n.type) {
        case "VariableDeclaration":
          if (n.kind === "var") for (const d of n.declarations) this.pattern(d.id, "var");
          break;
        case "Program": case "BlockStatement": for (const st of n.body) this.vars(st); break;
        case "IfStatement": this.vars(n.consequent); this.vars(n.alternate); break;
        case "LabeledStatement": case "WhileStatement": case "DoWhileStatement":
        case "ForStatement": case "ForInStatement": case "ForOfStatement":
          this.vars(n.init ?? n.left);
          this.vars(n.body);
          break;
        case "SwitchStatement":
          for (const c of n.cases) for (const st of c.consequent) this.vars(st);
          break;
        case "TryStatement":
          this.vars(n.block);
          this.vars(n.handler?.body);
          this.vars(n.finalizer);
          break;
      }
    }
    hoist(statements) {
      for (const st of statements) {
        if (st.type === "FunctionDeclaration" || st.type === "ClassDeclaration")
          this.declare(st.id.name, "let");
        if (st.type === "VariableDeclaration" && st.kind !== "var")
          for (const d of st.declarations) this.pattern(d.id, st.kind);
      }
      for (const st of statements) {
        if (st.type !== "FunctionDeclaration") continue;
        this.closure(st);
        this.store(st.id.name, true);
      }
    }
    closure(node, hint = "", kind = 0, implicit = false) {
      const fn = new FunctionCompiler(this.p, this, node, hint, kind, implicit);
      fn.compile(node.body);
      this.emit("closure", fn.index);
    }
    compile(body) {
      const n = this.node;
      const args = n?.params ?? [];
      if (n?.type === "FunctionExpression" && n.id) {
        this.scope();
        this.declare(n.id.name, "const");
        this.emit("callee");
        this.store(n.id.name, true);
      }
      const scope = this.scope();
      if (this.kind === 2) {
        this.newTarget = this.local();
        this.emit("this");
        this.emit("setLocal", this.newTarget);
        this.declare("this", "const");
        this.emit("uninit");
        this.store("this", true);
      }
      for (const arg of args) this.pattern(arg, "param");
      if (n && !(this.flags & 4) && !scope.has("arguments")) {
        // Materialize only for functions (or their arrows) that use it.
        this.argumentsSlot = this.local();
        scope.set("arguments", {name:"arguments", index:this.argumentsSlot, up:false, kind:"arguments"});
      }
      for (let i = 0; i < args.length; ++i) {
        const rest = args[i].type === "RestElement";
        if (rest) this.flags |= 64;
        this.emit(rest ? "rest" : "getLocal", i);
        this.bind(rest ? args[i].argument : args[i], true);
      }
      if (this.flags & 2) this.emit("generatorStart");
      if (this.kind === 1) {
        this.emit("this");
        this.emit("initFields");
        this.emit("pop");
      }
      if (this.kind === 2 && this.flags & 128) {
        this.flags |= 64;
        this.emit("rest", 0);
        this.superCall(null);
        this.emit("pop");
      }
      if (body.type === "BlockStatement" || body.type === "Program") {
        if (args.some(a => a.type !== "Identifier")) {
          this.parameterScope = scope;
          this.bodyScope = this.scope();
        }
        this.vars(body);
        this.hoist(body.body);
        for (const st of body.body) this.statement(st);
        this.emit("undef");
      } else this.expr(body);
      this.finishReturn();
      if (this.usesArguments) {
        this.flags |= 64;
        const slot = this.argumentsSlot;
        // Preserve absolute jump targets when installing the prologue.
        for (const ins of this.code) {
          if (ins.branch) ins.args[ins.op === "delegateResult" ? 0 : ins.args.length - 1] += 3;
        }
        this.code.unshift({op:"newCell",args:[slot],start:n.start},
                          {op:"arguments",args:[],start:n.start},
                          {op:"setCell",args:[slot],start:n.start});
      }
    }

    // Evaluate the base and computed key exactly once, before the RHS.
    reference(n) {
      if (n.type === "Identifier") return {
        load: () => this.read(n.name), store: () => this.store(n.name, false)
      };
      if (!member(n)) unsupported(n);
      const base = this.local();
      const sup = n.object.type === "Super";
      if (sup) this.read("this");
      else this.expr(n.object);
      this.emit("setLocal", base);
      const key = n.computed ? this.local() : this.p.atom(keyName(n.property));
      if (n.computed) {
        this.expr(n.property);
        this.emit("toKey");
        this.emit("setLocal", key);
      }
      const prepare = () => {
        if (sup) this.home();
        this.emit("getLocal", base);
        if (n.computed) this.emit("getLocal", key);
      };
      return {
        load: () => {
          prepare();
          if (sup) this.emit("getSuper", n.computed ? 0 : key, n.computed ? 2 : 0);
          else if (n.computed) this.emit("getElem");
          else this.emit("getPropW", key);
        },
        store: () => {
          const value = this.local();
          this.emit("setLocal", value);
          prepare();
          this.emit("getLocal", value);
          if (sup) this.emit("putSuper", n.computed ? 0 : key, n.computed ? 2 : 0);
          else if (n.computed) this.emit("setElem");
          else this.emit("setProp", key);
          this.emit("pop");
        }
      };
    }
    assign(n) {
      const left = n.left;
      if (left.type === "ObjectPattern" || left.type === "ArrayPattern") {
        this.expr(n.right);
        this.emit("dup");
        this.bind(left, false);
        return;
      }
      const ref = this.reference(left);
      const op = n.operator.slice(0, -1);
      if (op) ref.load();
      const skip = logical.has(op) ? this.jump(logical.get(op)) : null;
      this.expr(n.right, !op || skip ? patternName(left) : "");
      if (op && !skip) this.emit(binary.get(op));
      this.emit("dup");
      ref.store();
      if (skip) this.patch(skip);
    }
    bind(n, init) {
      switch (n.type) {
        case "Identifier": this.store(n.name, init); break;
        case "MemberExpression": this.reference(n).store(); break;
        case "AssignmentPattern": {
          const skip = this.jump("jumpIfNotUndef");
          this.emit("pop");
          this.expr(n.right, patternName(n.left));
          this.patch(skip);
          this.bind(n.left, init);
          break;
        }
        case "ObjectPattern": {
          this.emit("requireCoercible");
          const keys = [];
          for (const item of n.properties) {
            if (item.type === "RestElement") {
              for (const key of keys) {
                if (typeof key === "number") this.emit("getLocal", key);
                else this.push(key);
              }
              this.emit("objRest", keys.length);
              this.bind(item.argument, init);
              return;
            }
            this.emit("dup");
            if (item.computed) {
              this.expr(item.key);
              this.emit("toKey");
              this.emit("dup");
              const tmp = this.local();
              this.emit("setLocal", tmp);
              keys.push(tmp);
              this.emit("destructElem");
            } else {
              const key = keyName(item.key);
              keys.push(key);
              this.emit("destructProp", this.p.atom(key));
            }
            this.bind(item.value, init);
          }
          this.emit("pop");
          break;
        }
        case "ArrayPattern": {
          const slot = this.local(2);
          this.emit("getIter", slot, 1);
          const handler = this.jump("pushFinally");
          this.guards.push({slot});
          for (const item of n.elements) {
            const rest = item?.type === "RestElement";
            this.emit(rest ? "iterRest" : "iterStep", slot);
            if (item) this.bind(rest ? item.argument : item, init);
            else this.emit("pop");
          }
          this.guards.pop();
          this.emit("popTry");
          this.emit("iterClose", slot);
          this.iteratorFailure(handler, slot);
          break;
        }
        default: unsupported(n);
      }
    }
    iteratorFailure(handler, slot) {
      const done = this.jump();
      this.patch(handler);
      this.emit("iterCloseQuiet", slot);
      this.emit("throwError");
      this.patch(done);
    }
    // A chain owns the short-circuit jumps of every uninterrupted link.
    // Parentheses terminate it so that (x?.a).b can still throw.
    link(n, jumps, receiver = false, deleting = false) {
      const child = (node, method) => {
        if (chain(node) && !node.extra?.parenthesized) this.link(node, jumps, method);
        else if (method && member(node)) this.access(node, false, true);
        else {
          this.expr(node);
          if (method) this.emit("undef");
        }
      };
      if (member(n)) {
        if (n.object.type === "Super") {
          this.home();
          this.read("this");
          if (n.computed) this.expr(n.property);
          this.emit("getSuper", n.computed ? 0 : this.p.atom(keyName(n.property)),
                    (n.computed ? 2 : 0) | (receiver ? 1 : 0));
          return;
        }
        child(n.object, false);
        if (n.optional) jumps.push(this.jump("optChain"));
        if (n.computed) {
          if (receiver) this.emit("dup");
          this.expr(n.property);
          this.emit(deleting ? "delElem" : "getElem");
          if (receiver) this.emit("swap");
        } else {
          this.emit(deleting ? "delProp" : receiver ? "getMethod" : "getProp", this.p.atom(keyName(n.property)));
        }
      } else {
        const ctor = n.type === "NewExpression";
        if (n.callee.type === "Super") return this.superCall(this.args(n.arguments));
        if (ctor) {
          this.expr(n.callee);
          this.emit("undef");
        } else child(n.callee, true);
        if (n.optional) jumps.push(this.jump("optCall"));
        const argc = this.args(n.arguments);
        if (argc == null) this.emit(ctor ? "newSpread" : "callSpread");
        else this.emit(ctor ? "new" : "call", argc);
        if (receiver) this.emit("undef");
      }
    }
    access(n, deleting = false, receiver = false) {
      const jumps = [];
      this.link(n, jumps, receiver, deleting);
      if (!jumps.length) return;
      const skip = deleting || receiver ? this.jump() : null;
      for (const jump of jumps) this.patch(jump);
      if (deleting) {
        this.emit("pop");
        this.emit("trueValue");
      }
      if (receiver) this.emit("undef");
      if (skip) this.patch(skip);
    }
    args(items) {
      if (items.some(item => item.type === "SpreadElement")) {
        this.array(items);
        return null;
      }
      for (const arg of items) this.expr(arg);
      return items.length;
    }
    array(items) {
      if (items.every(item => item && item.type !== "SpreadElement")) {
        for (const item of items) this.expr(item);
        this.emit("newArray", items.length);
        return;
      }
      this.emit("newArray", 0);
      for (const item of items) {
        const spread = item?.type === "SpreadElement";
        if (item) this.expr(spread ? item.argument : item);
        else this.emit("uninit"); // Array elisions use the VM hole marker.
        this.emit(spread ? "arraySpread" : "arrayPush");
      }
    }
    object(n) {
      this.emit("newObject", Math.min(n.properties.length, 65536));
      for (const prop of n.properties) {
        if (prop.type === "SpreadElement") {
          this.expr(prop.argument);
          this.emit("objectSpread");
          continue;
        }
        const name = prop.computed ? "" : keyName(prop.key);
        if (prop.computed) {
          this.expr(prop.key);
          this.emit("toKey");
        }
        const isGet = prop.kind === "get", isSet = prop.kind === "set";
        if (prop.type === "ObjectMethod") {
          this.closure(prop, name ? (isGet ? "get " : isSet ? "set " : "") + name : "");
          this.emit("setHome", prop.computed ? 2 : 1);
          if (prop.computed) this.emit("nameByKey", isGet ? 1 : isSet ? 2 : 0);
        } else {
          this.expr(prop.value, name);
          if (prop.computed && anonymous(prop.value)) this.emit("nameByKey", 0);
        }
        if (isGet || isSet) {
          if (prop.computed) this.emit("defineAccessorElem", isSet);
          else this.emit("defineAccessor", this.p.atom(name), isSet);
        } else if (prop.computed) this.emit("defineElem");
        else this.emit("defineField", this.p.atom(name));
      }
    }

    expr(n, hint = "") {
      const start = this.start;
      this.start = n.start;
      switch (n.type) {
        case "Identifier": this.read(n.name); break;
        case "ThisExpression": this.read("this"); break;
        case "StringLiteral": case "NumericLiteral": this.push(n.value); break;
        case "BooleanLiteral": this.emit(n.value ? "trueValue" : "falseValue"); break;
        case "BigIntLiteral": this.push(BigInt(n.value)); break;
        case "NullLiteral": this.emit("null"); break;
        case "RegExpLiteral": this.push(n.pattern); this.push(n.flags); this.emit("regExp"); break;
        case "ObjectExpression": this.object(n); break;
        case "ArrayExpression": this.array(n.elements); break;
        case "ClassExpression": this.classValue(n, hint); break;
        case "ArrowFunctionExpression": case "FunctionExpression": this.closure(n, hint); break;
        case "AssignmentExpression": this.assign(n); break;
        case "UpdateExpression": {
          const ref = this.reference(n.argument);
          ref.load();
          this.emit("toNumeric");
          if (!n.prefix) this.emit("dup");
          this.emit(n.operator === "++" ? "inc" : "dec");
          if (n.prefix) this.emit("dup");
          ref.store();
          break;
        }
        case "BinaryExpression":
          this.expr(n.left);
          this.expr(n.right);
          if (!binary.has(n.operator)) unsupported(n);
          this.emit(binary.get(n.operator));
          break;
        case "LogicalExpression": {
          this.expr(n.left);
          const done = this.jump(logical.get(n.operator));
          this.expr(n.right);
          this.patch(done);
          break;
        }
        case "UnaryExpression": {
          const arg = n.argument;
          if (n.operator === "typeof" && arg.type === "Identifier" && !this.lookup(arg.name))
            this.emit("typeofGlobal", this.p.global(arg.name));
          else if (n.operator === "delete" && member(arg)) this.access(arg, true);
          else {
            this.expr(arg);
            if (n.operator === "void" || n.operator === "delete") {
              this.emit("pop");
              this.emit(n.operator === "void" ? "undef" : "trueValue");
            } else this.emit(unary.get(n.operator));
          }
          break;
        }
        case "SequenceExpression":
          for (let i = 0; i < n.expressions.length; ++i) {
            if (i) this.emit("pop");
            this.expr(n.expressions[i]);
          }
          break;
        case "ConditionalExpression": {
          this.expr(n.test);
          const otherwise = this.jump("jumpIfFalse");
          this.expr(n.consequent);
          const done = this.jump();
          this.patch(otherwise);
          this.expr(n.alternate);
          this.patch(done);
          break;
        }
        case "MemberExpression": case "OptionalMemberExpression":
        case "NewExpression": case "CallExpression": case "OptionalCallExpression":
          this.access(n);
          break;
        case "TemplateLiteral":
          for (let i = 0; i < n.quasis.length; ++i) {
            this.push(n.quasis[i].value.cooked);
            if (i < n.expressions.length) {
              this.expr(n.expressions[i]);
              this.emit("toStr");
            }
          }
          this.emit("concat", n.quasis.length + n.expressions.length);
          break;
        case "TaggedTemplateExpression":
          if (member(n.tag)) this.access(n.tag, false, true);
          else { this.expr(n.tag); this.emit("undef"); }
          this.emit("template", this.p.template(n.quasi.quasis));
          for (const item of n.quasi.expressions) this.expr(item);
          this.emit("call", n.quasi.expressions.length + 1);
          break;
        case "AwaitExpression": this.expr(n.argument); this.emit("awaitValue"); break;
        case "YieldExpression": {
          if (n.argument) this.expr(n.argument);
          else this.emit("undef");
          if (n.delegate) this.delegate();
          else {
            if (this.flags & 1) this.emit("awaitValue");
            const resume = this.jump("yieldValue");
            if (this.flags & 1) this.emit("awaitValue");
            this.returnValue();
            this.patch(resume);
          }
          break;
        }
        default: unsupported(n);
      }
      this.start = start;
    }

    // A generator resumes at its target for next, falls through for return,
    // and resumes one instruction later for a delegated throw.
    delegate() {
      const slot = this.local(2), async = !!(this.flags & 1), flags = async ? 4 : 0;
      this.emit(async ? "getAsyncIter" : "getIter", slot, 2);
      this.emit("undef");
      const top = this.code.length;
      const step = mode => {
        const missing = this.jump("delegateCall", slot, flags | mode);
        if (async) this.emit("awaitValue");
        return [missing, this.result(mode)];
      };
      const [, next] = step(0);
      const yieldAt = this.code.length;
      this.back(top, "yieldStar");
      const ret = this.jump();
      const [noThrow, thrown] = step(1);
      this.back(yieldAt);
      this.patch(noThrow);
      this.emit("pop");
      this.close(slot, async);
      this.emit("throwType", this.p.literal("The delegated iterator does not provide a throw() method."));
      this.patch(ret);
      if (async) this.emit("awaitValue");
      const [noReturn, returned] = step(2);
      this.back(yieldAt);
      this.patch(noReturn);
      this.patch(returned);
      this.returnValue();
      this.patch(next);
      this.patch(thrown);
    }
    result(mode) {
      const ins = this.emit("delegateResult", 0, mode);
      ins.branch = true;
      return ins;
    }
    close(slot, async) {
      if (!async) return this.emit("iterClose", slot);
      const skip = this.jump("asyncClose", slot);
      this.emit("awaitValue");
      this.emit("checkObject");
      this.emit("pop");
      this.patch(skip);
    }
    finishReturn() {
      if (this.kind) {
        if (this.kind === 2) this.emit("getCell", this.lookup("this").index);
        else this.emit("this");
        this.emit("ctorReturn", this.kind === 2);
      }
      this.emit("returnValue");
    }
    returnValue() {
      if (this.guards.length) {
        const tmp = this.local();
        this.emit("setLocal", tmp);
        this.cleanup(0);
        this.emit("getLocal", tmp);
      }
      this.finishReturn();
    }
    // Inline the active finally clauses on a non-local jump. A finally
    // clause resolves names and loop labels in its own enclosing scope.
    cleanup(depth) {
      const {guards, scopes, targets} = this;
      for (let i = guards.length - 1; i >= depth; --i) {
        const g = guards[i];
        this.emit("popTry");
        if (g.slot != null) this.close(g.slot, g.async);
        if (g.body) {
          this.guards = guards.slice(0, i);
          this.scopes = scopes.slice(0, g.scopes);
          this.targets = targets.slice(0, g.targets);
          this.statement(g.body);
        }
      }
      this.guards = guards;
      this.scopes = scopes;
      this.targets = targets;
    }
    tryCatch(n) {
      if (!n.handler) return this.statement(n.block);
      const handler = this.jump("pushCatch");
      this.guards.push({});
      this.statement(n.block);
      this.guards.pop();
      this.emit("popTry");
      const after = this.jump();
      this.patch(handler);
      this.scope();
      const param = n.handler.param;
      if (param) {
        this.pattern(param, "let");
        this.bind(param, true);
      } else this.emit("pop");
      this.statement(n.handler.body);
      this.scopes.pop();
      this.patch(after);
    }
    tryStatement(n) {
      if (!n.finalizer) return this.tryCatch(n);
      const handler = this.jump("pushFinally");
      this.guards.push({body:n.finalizer, scopes:this.scopes.length, targets:this.targets.length});
      this.tryCatch(n);
      this.guards.pop();
      this.emit("popTry");
      this.statement(n.finalizer);
      const after = this.jump();
      this.patch(handler);
      const err = this.local();
      this.emit("setLocal", err);
      this.statement(n.finalizer);
      this.emit("getLocal", err);
      this.emit("throwError");
      this.patch(after);
    }

    target(labels, kind, depth = this.guards.length) {
      const target = {labels, kind, depth, keep:this.guards.length, breaks:[], continues:[]};
      this.targets.push(target);
      return target;
    }
    end(target) {
      this.targets.pop();
      for (const br of target.breaks) this.patch(br);
    }
    branch(n) {
      const next = n.type === "ContinueStatement";
      for (let i = this.targets.length - 1; i >= 0; --i) {
        const target = this.targets[i];
        if (next && target.kind !== "loop") continue;
        if (n.label ? !target.labels.includes(n.label.name) : target.kind === "block") continue;
        this.cleanup(next ? target.keep : target.depth);
        (next ? target.continues : target.breaks).push(this.jump());
        return;
      }
      unsupported(n);
    }
    switchStatement(n, labels) {
      const target = this.target(labels, "switch");
      this.expr(n.discriminant);
      const value = this.local();
      this.emit("setLocal", value);
      this.scope();
      this.hoist(n.cases.flatMap(c => c.consequent));
      const jumps = n.cases.map(c => {
        if (!c.test) return null;
        this.emit("getLocal", value);
        this.expr(c.test);
        this.emit("strictEq");
        return this.jump("jumpIfTrue");
      });
      const fallback = this.jump();
      for (let i = 0; i < n.cases.length; ++i) {
        this.patch(jumps[i] ?? fallback);
        for (const st of n.cases[i].consequent) this.statement(st);
      }
      if (!jumps.includes(null)) this.patch(fallback);
      this.scopes.pop();
      this.end(target);
    }
    loop(n, labels) {
      const target = this.target(labels, "loop");
      const scope = this.scope();
      if (n.init?.type === "VariableDeclaration") {
        this.hoist([n.init]);
        this.statement(n.init);
      } else if (n.init) {
        this.expr(n.init);
        this.emit("pop");
      }
      const top = this.code.length;
      const bottom = n.type === "DoWhileStatement";
      if (n.test && !bottom) {
        this.expr(n.test);
        target.breaks.push(this.jump("jumpIfFalse"));
      }
      this.statement(n.body);
      for (const jump of target.continues) this.patch(jump);
      // A closure created by the body retains the previous iteration's cell.
      for (const {index} of scope.values()) {
        this.emit("getCell", index);
        this.emit("newCell", index);
        this.emit("setCell", index);
      }
      if (n.update) {
        this.expr(n.update);
        this.emit("pop");
      }
      if (bottom) this.expr(n.test);
      this.back(top, bottom ? "jumpIfTrue" : "jump");
      this.end(target);
      this.scopes.pop();
    }
    iterate(n, labels) {
      const slot = this.local(2), scope = this.scope();
      const declaration = n.left.type === "VariableDeclaration";
      if (declaration) this.hoist([n.left]);
      this.expr(n.right);
      const keys = n.type === "ForInStatement";
      if (keys) this.emit("forIn", slot);
      else this.emit(n.await ? "getAsyncIter" : "getIter", slot, n.await ? 4 : 0);
      const depth = this.guards.length;
      let handler, exit;
      if (!keys && !n.await) handler = this.jump("pushFinally");
      const top = this.code.length;
      if (n.await) {
        this.emit("undef");
        this.emit("delegateCall", slot, 12, 0);
        this.emit("awaitValue");
        exit = this.result(0);
        handler = this.jump("pushFinally");
      } else exit = this.jump("iterNext", slot);
      if (handler) this.guards.push({slot, async:n.await});
      const target = this.target(labels, "loop", depth);
      for (const {index} of scope.values()) this.emit("newCell", index);
      this.bind(declaration ? n.left.declarations[0].id : n.left, declaration);
      this.statement(n.body);
      for (const jump of target.continues) this.patch(jump);
      if (n.await) this.emit("popTry");
      this.back(top);
      if (handler) this.guards.pop();
      if (n.await) {
        this.patch(handler);
        const swallow = this.jump("pushCatch");
        this.close(slot, true);
        this.emit("popTry");
        const rethrow = this.jump();
        this.patch(swallow);
        this.emit("pop");
        this.patch(rethrow);
        this.emit("throwError");
        this.patch(exit);
        this.emit("pop");
      } else {
        this.patch(exit);
        if (handler) {
          this.emit("popTry");
          this.iteratorFailure(handler, slot);
        }
      }
      this.end(target);
      this.scopes.pop();
    }
    statement(n) {
      const labels = [];
      while (n.type === "LabeledStatement") {
        labels.push(n.label.name);
        n = n.body;
      }
      this.start = n.start;
      switch (n.type) {
        case "WhileStatement": case "DoWhileStatement": case "ForStatement": return this.loop(n, labels);
        case "ForOfStatement": case "ForInStatement": return this.iterate(n, labels);
        case "SwitchStatement": return this.switchStatement(n, labels);
      }
      const target = labels.length ? this.target(labels, "block") : null;
      switch (n.type) {
        case "EmptyStatement": case "DebuggerStatement": case "FunctionDeclaration": break;
        case "BlockStatement":
          this.scope();
          this.hoist(n.body);
          for (const item of n.body) this.statement(item);
          this.scopes.pop();
          break;
        case "VariableDeclaration":
          for (const d of n.declarations) {
            if (d.init) this.expr(d.init, patternName(d.id));
            else if (n.kind === "var") continue;
            else this.emit("undef");
            this.bind(d.id, true);
          }
          break;
        case "ClassDeclaration":
          this.classValue(n, n.id.name);
          this.store(n.id.name, true);
          break;
        case "IfStatement": {
          this.expr(n.test);
          const alternate = this.jump("jumpIfFalse");
          this.statement(n.consequent);
          const end = n.alternate ? this.jump() : null;
          this.patch(alternate);
          if (end) {
            this.statement(n.alternate);
            this.patch(end);
          }
          break;
        }
        case "BreakStatement": case "ContinueStatement": this.branch(n); break;
        case "ExpressionStatement": this.expr(n.expression); this.emit("pop"); break;
        case "ReturnStatement":
          if (n.argument) this.expr(n.argument);
          else this.emit("undef");
          this.returnValue();
          break;
        case "ThrowStatement": this.expr(n.argument); this.emit("throwError"); break;
        case "TryStatement": this.tryStatement(n); break;
        default: unsupported(n);
      }
      if (target) this.end(target);
    }

    home() {
      for (let fn = this; fn.flags & 4; fn = fn.parent) fn.flags |= 32;
      this.emit("home");
    }
    superCall(argc) {
      if (this.kind !== 2) throw new SyntaxError("super() requires a derived constructor");
      this.emit("superCall", argc ?? 0xffffffff, this.newTarget);
      const slot = this.lookup("this").index;
      this.emit("getCell", slot);
      this.emit("superBind");
      this.emit("dup");
      this.emit("setCell", slot);
      this.emit("dup");
      this.emit("initFields");
      this.emit("pop");
    }
    fields(n, items, names, isStatic) {
      if (!items.length) return;
      const fn = new FunctionCompiler(this.p, this, {start:n.start, end:n.end}, "", 0, true);
      fn.scope();
      for (const prop of items) {
        if (prop.type === "StaticBlock") {
          fn.scope();
          for (const item of prop.body) fn.vars(item);
          fn.hoist(prop.body);
          for (const item of prop.body) fn.statement(item);
          fn.scopes.pop();
          continue;
        }
        fn.start = prop.start;
        fn.emit("this");
        const name = prop.computed ? "" : keyName(prop.key);
        if (prop.computed) fn.read(names.get(prop));
        if (prop.value) fn.expr(prop.value, name);
        else fn.emit("undef");
        fn.emit("defineClassField", prop.computed ? 0 : this.p.atom(name), prop.computed);
        fn.emit("pop");
      }
      fn.emit("undef");
      fn.emit("returnValue");
      if (isStatic) this.emit("dup");
      this.emit("closure", fn.index);
      this.emit(isStatic ? "initStatic" : "setFields");
      if (isStatic) this.emit("pop");
    }
    classValue(n, hint) {
      this.scope();
      if (n.id) this.declare(n.id.name, "const");
      const name = n.id?.name ?? hint;
      const ctor = n.body.body.find(p => p.kind === "constructor");
      if (n.superClass) this.expr(n.superClass);
      const empty = {start:n.start, end:n.end, type:"BlockStatement", body:[]};
      this.closure(ctor ?? {start:n.start, end:n.end, body:empty}, name, n.superClass ? 2 : 1, !ctor);
      this.emit("makeClass", !!n.superClass);
      const fields = [], statics = [], keys = new Map();
      for (const prop of n.body.body) {
        if (prop === ctor) continue;
        if (prop.computed) {
          this.expr(prop.key);
          this.emit("toKey");
        }
        if (prop.type === "ClassMethod") {
          const key = prop.computed ? "" : keyName(prop.key);
          const access = prop.kind === "get" ? 4 : prop.kind === "set" ? 8 : 0;
          this.closure(prop, key ? (access === 4 ? "get " : access === 8 ? "set " : "") + key : "");
          this.emit("defineMethod", prop.computed ? 0 : this.p.atom(key),
                    (prop.static ? 1 : 0) | (prop.computed ? 2 : 0) | access);
        } else if (prop.type === "ClassProperty" || prop.type === "StaticBlock") {
          if (prop.computed) {
            const id = "%key" + prop.start;
            keys.set(prop, id);
            this.declare(id, "const");
            this.store(id, true);
          }
          (prop.static || prop.type === "StaticBlock" ? statics : fields).push(prop);
        } else unsupported(prop);
      }
      this.fields(n, fields, keys, false);
      this.emit("pop");
      if (n.id) {
        this.emit("dup");
        this.store(n.id.name, true);
      }
      this.fields(n, statics, keys, true);
      this.scopes.pop();
    }
  }

  return function (tables) {
    const schema = JSON.parse(tables);
    const operations = new Map(schema.operations.map((op, tag) => [op.name, {tag, operands:op.operands}]));
    return function (path, source, strip) {
      const {program} = parse(source, {sourceType:"script", allowReturnOutsideFunction:true, attachComment:false});
      const p = new Program(schema);
      new FunctionCompiler(p, null, null, "").compile(program);
      return new Writer().program(p, path, source, strip, operations);
    };
  };
})(exports.parse)
