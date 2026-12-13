// Structural verification follows PsychoScript module_bytes.rs. A valid
// checksum does not make decoded indices safe to use.
extension PSBC.Program {
    func validate(path: String, length: Int) throws {
        func invalid(_ what: String) -> ScriptError {
            .syntax("\(path): invalid precompiled module: \(what)")
        }
        func atom(_ i: UInt32) throws {
            guard i < atoms.count, atoms[Int(i)] != UInt32.max else { throw invalid("invalid atom") }
        }
        // Bound work even for a malformed input with a large number of
        // references to a single closure and many captured variables.
        var captureBudget = 4_000_000
        for function in prototypes {
            var cells = Set<UInt32>(), uses = Set<UInt32>(), written = Set<UInt32>()
            var checked = Set<UInt32>()
            func local(_ i: UInt32) throws {
                guard i < function.locals else { throw invalid("invalid local") }
            }
            func upvalue(_ i: UInt32) throws {
                guard i < function.captures.count else { throw invalid("invalid upvalue") }
            }
            func jump(_ pc: UInt32) throws {
                guard pc < function.code.count else { throw invalid("invalid jump") }
            }
            func iterator(_ i: UInt32, write: Bool = false) throws {
                try local(i)
                try local(i + 1)
                if write {
                    written.insert(i)
                    written.insert(i + 1)
                }
            }
            for (pc, ins) in function.code.enumerated() {
                let (a, b, c) = (ins.a, ins.b, ins.c)
                switch ins.op {
                case .closure:
                    guard a < prototypes.count else { throw invalid("invalid closure reference") }
                    guard checked.insert(a).inserted else { continue }
                    let captures = prototypes[Int(a)].captures
                    captureBudget -= captures.count
                    guard captureBudget >= 0 else { throw invalid("too many captures") }
                    for item in captures {
                        if item.upvalue {
                            try upvalue(item.index)
                        } else {
                            try local(item.index)
                            uses.insert(item.index)
                        }
                    }
                case .const, .throwType, .throwUnsupported, .throwSyntax, .throwRange, .throwReference:
                    guard a < constants.count else { throw invalid("invalid constant") }
                case .getGlobal, .typeofGlobal:
                    guard a < globals.count else { throw invalid("invalid global") }
                case .template:
                    guard a < templates.count else { throw invalid("invalid template") }
                case .newObject:
                    let maxProps = min(65_536, max(64, length == 0 ? function.code.count : length))
                    guard a <= maxProps else { throw invalid("invalid object size") }
                case .newCell:
                    try local(a)
                    cells.insert(a)
                case .getCell, .setCell, .getCellChk:
                    try local(a)
                    uses.insert(a)
                    if ins.op == .getCellChk { try atom(b) }
                case .setLocal, .addLocal, .addLocalI, .subLocalI, .incLocal, .decLocal:
                    try local(a)
                    written.insert(a)
                case .getLocal:
                    try local(a)
                case .arithLocalR, .arithLocalL, .superCall:
                    try local(b)
                case .getLocal2:
                    try local(a)
                    try local(b)
                case .arithLocals, .getElemLocalOff, .prepElemLocalOff, .setElemLocalOff:
                    try local(b)
                    try local(c)
                case .getPropLocal, .getLocalChk:
                    try local(a)
                    try atom(b)
                case .addMulLocals, .mulAddLocals, .subMulLocals, .mulSubLocals:
                    try local(a)
                    try local(b)
                    try local(c)
                case .dot2Locals:
                    try local(a & 0xffff)
                    try local(a >> 16)
                    try local(b & 0xffff)
                    try local(b >> 16)
                case .forLoopLt, .forLoopLe, .jumpIfFalseLtLocal, .jumpIfFalseLeLocal:
                    try local(a & 0xffff)
                    try local(a >> 16)
                    if ins.op == .forLoopLt || ins.op == .forLoopLe {
                        guard a & 0xff00_ff00 == 0 else { throw invalid("invalid loop slots") }
                        written.insert(a & 0xffff)
                    }
                    try jump(b)
                case .getUpval, .setUpval, .getUpvalChk:
                    try upvalue(a)
                    if ins.op == .getUpvalChk { try atom(b) }
                case .throwConst, .throwRef, .getProp, .setProp, .destructProp, .getPropW, .getMethod,
                     .delProp, .defineField, .defineAccessor, .defineClassField:
                    try atom(a)
                case .nameByKey:
                    guard a <= 2 else { throw invalid("invalid name mode") }
                case .defineMethod, .getSuper, .putSuper:
                    try atom(a)
                    let flags: UInt32 = ins.op == .defineMethod ? 15 : (ins.op == .getSuper ? 3 : 2)
                    guard b & ~flags == 0 else { throw invalid("invalid method flags") }
                case .jump, .jumpIfFalse, .jumpIfTrue, .jumpIfFalseKeep, .jumpIfTrueKeep, .jumpIfNotNullishKeep,
                     .jumpIfNotUndef, .optChain, .optCall, .pushCatch, .pushFinally:
                    try jump(a)
                case .jumpUnless: try jump(b)
                case .jumpUnlessI: try jump(c)
                case .yieldValue, .yieldDrop, .yieldStar:
                    try jump(a)
                    guard pc + (ins.op == .yieldStar ? 2 : 1) < function.code.count else {
                        throw invalid("invalid generator resume point")
                    }
                case .getIter, .getAsyncIter:
                    guard b <= 4 else { throw invalid("invalid iterator context") }
                    try iterator(a, write: true)
                case .iterNext, .asyncClose:
                    try iterator(a)
                    try jump(b)
                case .delegateCall:
                    try iterator(a)
                    try jump(c)
                    guard b <= 15, b & 3 <= 2, pc + 2 < function.code.count else {
                        throw invalid("invalid iterator delegation")
                    }
                case .delegateResult:
                    try jump(a)
                    guard b <= 2 else { throw invalid("invalid iterator result") }
                case .iterStep, .iterRest, .iterClose, .iterCloseQuiet: try iterator(a)
                case .forIn: try iterator(a, write: true)
                case .localStore:
                    guard a <= 9, b & 0xff00 == 0 else { throw invalid("invalid local store") }
                    try local(b & 0xff)
                    try local(b >> 16)
                    written.insert(b & 0xff)
                    if a < 4 { try local(c) }
                    if a == 4 {
                        guard c >> 24 == 0 else { throw invalid("invalid element offset") }
                        try local(c & 0xffff)
                    }
                case .nop, .pop, .dup, .dup2, .swap, .rot3, .rot3Back, .undef, .null, .trueValue, .falseValue,
                     .uninit, .int, .this, .callee, .arguments, .rest, .getElem, .setElem, .setElemDrop,
                     .destructElem, .writeKey, .delElem, .contains, .instanceOf, .defineElem, .defineAccessorElem,
                     .makeClass, .setFields, .initFields, .initStatic, .superBind, .setHome, .home, .ctorReturn,
                     .newArray, .arrayPush, .arraySpread, .objectSpread, .objRest, .requireCoercible, .toKey,
                     .add, .sub, .mul, .div, .mod, .pow, .bitAnd, .bitOr, .bitXor, .shl, .shr, .uShr, .eq, .ne,
                     .strictEq, .strictNe, .lt, .le, .gt, .ge, .arithI, .neg, .toNumber, .toNumeric, .not,
                     .bitNot, .typeof, .regExp, .inc, .dec, .toStr, .concat, .call, .callSpread, .new, .newSpread,
                     .returnValue, .generatorStart, .awaitValue, .throwError, .popTry, .checkObject,
                     .addI, .subI, .mulI, .divI:
                    break
                }
            }
            for slot in uses where slot < function.params || !cells.contains(slot) || written.contains(slot) {
                throw invalid("closure cell must be initialized exclusively by NewCell")
            }
        }
    }
}
