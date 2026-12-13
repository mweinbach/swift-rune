// The shared string and atom prefix is part of PSBC's format hash.
// PsychoScript 4afd35dc, builtins::image().atoms. Every byte below 128
// has a single-character string ID. Only the non-ASCII-table entries have
// atom IDs, with 0...3 reserved for the well-known symbols.
extension PSBC {
    static let baseStrings: [String] = {
        let names = [
            "Symbol(Symbol.iterator)", "Symbol(Symbol.asyncIterator)", "Symbol(Symbol.toPrimitive)",
            "Symbol(Symbol.toStringTag)", "length", "name", "prototype", "constructor", "message", "next",
            "done", "value", "then", "toString", "valueOf", "toJSON", "size", "return", "cause", "stack",
            "status", "reason", "errors", "byteLength", "byteOffset", "buffer",
        ]
        let ascii = (UInt8(0)..<128).map { String(Unicode.Scalar($0)) }
        return names + ascii + [
            "", "argumentsValues", "Object", "keys", "values", "entries", "hasOwn", "is", "assign", "freeze",
            "seal", "preventExtensions", "isFrozen", "isSealed", "isExtensible", "getPrototypeOf", "create",
            "defineProperty", "defineProperties", "getOwnPropertyDescriptor", "getOwnPropertyDescriptors",
            "getOwnPropertyNames", "hasOwnProperty", "isPrototypeOf", "propertyIsEnumerable",
            "toLocaleString", "call", "apply", "bind", "get caller", "set caller", "caller", "get arguments",
            "set arguments", "arguments", "Function", "Error", "isError", "TypeError", "RangeError",
            "SyntaxError", "ReferenceError", "AggregateError", "EvalError", "URIError", "Boolean", "Symbol",
            "asyncIterator", "iterator", "parse", "stringify", "JSON", "log", "info", "debug", "warn",
            "error", "dir", "table", "console", "parseInt", "parseFloat", "isNaN", "isFinite", "Array",
            "isArray", "of", "from", "join", "includes", "indexOf", "lastIndexOf", "at", "slice", "concat",
            "flat", "reverse", "sort", "toSorted", "toReversed", "with", "push", "unshift", "pop", "shift",
            "splice", "toSpliced", "fill", "copyWithin", "map", "filter", "forEach", "some", "every", "find",
            "findIndex", "findLast", "findLastIndex", "reduce", "reduceRight", "flatMap", "String",
            "fromCharCode", "fromCodePoint", "raw", "toLowerCase", "toUpperCase", "toLocaleLowerCase",
            "toLocaleUpperCase", "trim", "trimStart", "trimLeft", "trimEnd", "trimRight", "localeCompare",
            "normalize", "split", "startsWith", "endsWith", "replace", "replaceAll", "match", "matchAll",
            "search", "repeat", "padStart", "padEnd", "charAt", "substring", "substr", "isWellFormed",
            "toWellFormed", "charCodeAt", "codePointAt", "[Symbol.iterator]", "Number", "MAX_SAFE_INTEGER",
            "MIN_SAFE_INTEGER", "MAX_VALUE", "MIN_VALUE", "EPSILON", "NaN", "POSITIVE_INFINITY",
            "NEGATIVE_INFINITY", "isInteger", "isSafeInteger", "toFixed", "toExponential", "toPrecision",
            "PI", "E", "LN2", "LN10", "LOG2E", "LOG10E", "SQRT2", "SQRT1_2", "random", "max", "min", "hypot",
            "abs", "acos", "acosh", "asin", "asinh", "atan", "atan2", "atanh", "floor", "ceil", "round",
            "trunc", "sign", "sqrt", "cbrt", "pow", "cos", "cosh", "sin", "sinh", "tan", "tanh", "log2",
            "log10", "log1p", "exp", "expm1", "f16round", "fround", "clz32", "imul", "sumPrecise", "Math",
            "Map", "get", "has", "set", "getOrInsert", "getOrInsertComputed", "delete", "clear", "Set", "add",
            "Promise", "all", "allSettled", "race", "any", "resolve", "reject", "withResolvers", "try",
            "catch", "finally", "throw", "Iterator", "take", "drop", "toArray", "[Symbol.asyncIterator]",
            "Infinity", "undefined",
        ]
    }()

    static let baseAtoms: [UInt32] = Array(0..<26) + Array(154..<377)
}

/*
MIT License

Copyright (c) 2026 Anomaly

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
*/
