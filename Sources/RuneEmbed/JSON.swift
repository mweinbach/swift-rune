import Foundation

private func parse<T: Decodable>(_ input: String) throws -> T {
    do { return try JSONDecoder().decode(T.self, from: Data(input.utf8)) }
    catch { throw PatchError.invalidJSON(String(describing: error)) }
}

private func encode<T: Encodable>(_ value: T) throws -> String {
    do {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes, .sortedKeys]
        return String(decoding: try encoder.encode(value), as: UTF8.self)
    } catch { throw PatchError.invalidJSON(String(describing: error)) }
}

public func parseTreeJSON(_ input: String) throws -> TreeSpec { try parse(input) }
public func parsePatchJSON(_ input: String) throws -> Patch { try parse(input) }
public func parseCommandJSON(_ input: String) throws -> HostCommand { try parse(input) }
public func encodeEventJSON(_ event: EmbedEvent) throws -> String { try encode(event) }
public func encodeEventsJSON(_ events: [EmbedEvent]) throws -> String { try encode(events) }
