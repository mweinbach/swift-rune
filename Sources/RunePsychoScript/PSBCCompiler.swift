// PSBC v3, PsychoScript module_bytes.rs. The compiler and decoder share
// one opcode numbering, operand schema and prefix of interned identifiers.
#if !RunePsychoScriptRuntimeOnly
import Foundation

struct PSCompilerSchema: Encodable {
    struct Operation: Encodable {
        let name: String
        let operands: String
    }

    let strings = PSBC.baseStrings
    let atoms = PSBC.baseAtoms
    let operations = (0...255).compactMap { tag -> Operation? in
        guard let op = PSOpcode(rawValue: UInt8(tag)) else { return nil }
        let operands: String = switch op.operands {
        case .none: ""
        case .unsigned: "u"
        case .signed: "s"
        case .flag, .byte: "b"
        case .pair: "uu"
        case .signedSecond: "us"
        case .flagSecond, .byteSecond: "ub"
        case .byteAndPair, .mathPair: "buu"
        case .pairWithByte: "ubu"
        case .mathSigned: "bs"
        case .mathLocal: "bu"
        case .mathSignedJump: "bsu"
        }
        return Operation(name: String(describing: op), operands: operands)
    }

    static func json() throws -> String {
        let bytes = try JSONEncoder().encode(Self())
        return String(decoding: bytes, as: UTF8.self)
    }
}
#endif
