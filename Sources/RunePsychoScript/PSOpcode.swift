// PsychoScript 4afd35dc, module_bytes.rs define_op_codec! (PSBC v3).
// The serialized tag order is part of the format ID. Never use these values
// as native QuickJS opcodes.
enum PSOpcode: UInt8 {
    case nop, pop, dup, dup2, swap, rot3, rot3Back, undef, null, trueValue, falseValue, uninit, int, const
    case getLocal, getLocal2, setLocal, getLocalChk, newCell, getCell, getCellChk, setCell, getUpval
    case getUpvalChk, setUpval, getGlobal, typeofGlobal, throwConst, throwRef, throwType, throwUnsupported
    case throwSyntax, throwRange, this, callee, arguments, rest, getProp, setProp, getElem, getElemLocalOff
    case setElem, setElemDrop, prepElemLocalOff, setElemLocalOff, destructProp, destructElem, getPropW
    case writeKey, getMethod, delProp, delElem, contains, instanceOf, defineField, defineElem
    case defineAccessor, defineAccessorElem, nameByKey, makeClass, defineMethod, setFields, initFields
    case initStatic, superCall, superBind, getSuper, putSuper, throwReference, setHome, home, ctorReturn
    case defineClassField, newObject, newArray, arrayPush, arraySpread, objectSpread, objRest
    case requireCoercible, toKey, add, sub, mul, div, mod, pow, bitAnd, bitOr, bitXor, shl, shr, uShr, eq
    case ne, strictEq, strictNe, lt, le, gt, ge, arithI, arithLocals, arithLocalR, arithLocalL, neg
    case toNumber, toNumeric, not, bitNot, typeof, regExp, inc, dec, toStr, concat, template, addLocal
    case addLocalI, subLocalI, incLocal, decLocal, jump, jumpIfFalse, jumpIfTrue, jumpUnless, jumpUnlessI
    case jumpIfFalseLtLocal, jumpIfFalseLeLocal, jumpIfFalseKeep, jumpIfTrueKeep, jumpIfNotNullishKeep
    case jumpIfNotUndef, optChain, optCall, closure, call, callSpread, new, newSpread, returnValue
    case generatorStart, awaitValue, yieldValue, yieldDrop, yieldStar, throwError, pushCatch, pushFinally
    case popTry, getIter, iterNext, delegateCall, delegateResult, getAsyncIter, asyncClose, checkObject
    case iterStep, iterRest, iterClose, iterCloseQuiet, forIn, localStore, getPropLocal, addI, subI, mulI
    case divI, addMulLocals, mulAddLocals, subMulLocals, mulSubLocals, dot2Locals, forLoopLt, forLoopLe

    enum Operands {
        case none, unsigned, signed, flag, byte
        case pair, signedSecond, flagSecond, byteSecond, byteAndPair, pairWithByte
        case mathSigned, mathPair, mathLocal, mathSignedJump
    }

    var operands: Operands {
        switch self {
        case .nop, .pop, .dup, .dup2, .swap, .rot3, .rot3Back, .undef, .null, .trueValue, .falseValue,
             .uninit, .this, .callee, .arguments, .getElem, .setElem, .setElemDrop, .destructElem,
             .writeKey, .delElem, .contains, .instanceOf, .defineElem, .setFields, .initFields,
             .initStatic, .superBind, .home, .arrayPush, .arraySpread, .objectSpread, .requireCoercible,
             .toKey, .add, .sub, .mul, .div, .mod, .pow, .bitAnd, .bitOr, .bitXor, .shl, .shr, .uShr, .eq,
             .ne, .strictEq, .strictNe, .lt, .le, .gt, .ge, .neg, .toNumber, .toNumeric, .not, .bitNot,
             .typeof, .regExp, .inc, .dec, .toStr, .callSpread, .newSpread, .returnValue, .generatorStart,
             .awaitValue, .throwError, .popTry, .checkObject:
            .none
        case .int, .addI, .subI, .mulI, .divI:
            .signed
        case .const, .getLocal, .setLocal, .newCell, .getCell, .setCell, .getUpval, .setUpval, .getGlobal,
             .typeofGlobal, .throwConst, .throwRef, .throwType, .throwUnsupported, .throwSyntax,
             .throwRange, .rest, .getProp, .setProp, .destructProp, .getPropW, .getMethod, .delProp,
             .defineField, .throwReference, .setHome, .newObject, .newArray, .objRest, .concat, .template,
             .addLocal, .incLocal, .decLocal, .jump, .jumpIfFalse, .jumpIfTrue, .jumpIfFalseKeep,
             .jumpIfTrueKeep, .jumpIfNotNullishKeep, .jumpIfNotUndef, .optChain, .optCall, .closure,
             .call, .new, .yieldValue, .yieldDrop, .yieldStar, .pushCatch, .pushFinally, .iterStep,
             .iterRest, .iterClose, .iterCloseQuiet, .forIn:
            .unsigned
        case .getLocal2, .getLocalChk, .getCellChk, .getUpvalChk, .superCall, .jumpIfFalseLtLocal,
             .jumpIfFalseLeLocal, .iterNext, .asyncClose, .getPropLocal, .dot2Locals, .forLoopLt,
             .forLoopLe:
            .pair
        case .getElemLocalOff, .prepElemLocalOff, .setElemLocalOff, .localStore, .addMulLocals,
             .mulAddLocals, .subMulLocals, .mulSubLocals:
            .byteAndPair
        case .defineAccessor, .defineClassField:
            .flagSecond
        case .defineAccessorElem, .makeClass, .ctorReturn:
            .flag
        case .nameByKey:
            .byte
        case .defineMethod, .getSuper, .putSuper, .getIter, .delegateResult, .getAsyncIter:
            .byteSecond
        case .arithI:
            .mathSigned
        case .arithLocals:
            .mathPair
        case .arithLocalR, .arithLocalL, .jumpUnless:
            .mathLocal
        case .addLocalI, .subLocalI:
            .signedSecond
        case .jumpUnlessI:
            .mathSignedJump
        case .delegateCall:
            .pairWithByte
        }
    }
}
