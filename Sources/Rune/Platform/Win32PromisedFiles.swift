import Foundation

/// A bounded parser for the Windows FileGroupDescriptorW clipboard format.
/// Retain the original lindex even when directory entries are skipped.
internal struct Win32PromisedFiles: Sendable, Equatable {
    struct Entry: Sendable, Equatable {
        let index: Int32
        var name: String
        let size: UInt64?
    }

    static let maxCount = 4096
    static let descriptorSize = 592
    static let filenameOffset = 72
    let totalDescriptors: Int
    var entries: [Entry]

    init(_ data: Data) {
        let parsed: (Int, [Entry]) = data.withUnsafeBytes { raw in
            func field(_ offset: Int) -> UInt32 {
                UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: offset, as: UInt32.self))
            }
            guard raw.count >= 4 else { return (0, []) }
            let count = field(0)
            guard count > 0, count <= UInt32(Self.maxCount),
                  raw.count >= 4 + Int(count) * Self.descriptorSize else { return (0, []) }
            var records: [Entry] = []
            records.reserveCapacity(Int(count))
            for i in 0..<Int(count) {
                let offset = 4 + i * Self.descriptorSize
                let flags = field(offset)
                if flags & 4 != 0, field(offset + 36) & 0x10 != 0 { continue }
                var utf16: [UInt16] = []
                for j in stride(from: Self.filenameOffset, to: Self.descriptorSize, by: 2) {
                    let unit = UInt16(littleEndian: raw.loadUnaligned(fromByteOffset: offset + j, as: UInt16.self))
                    guard unit != 0 else { break }
                    utf16.append(unit)
                }
                let size = flags & 0x40 == 0 ? nil : UInt64(field(offset + 64)) << 32 | UInt64(field(offset + 68))
                records.append(Entry(index: Int32(i), name: String(decoding: utf16, as: UTF16.self), size: size))
            }
            return (Int(count), records)
        }
        totalDescriptors = parsed.0
        entries = parsed.1
        let names = PromisedFile.uniqueNames(entries.map(\.name))
        for i in entries.indices { entries[i].name = names[i] }
    }

    var hoverPaths: [URL] { entries.map { URL(fileURLWithPath: "/" + $0.name) } }

    #if !os(WASI)
    /// Copy streams to new private local files only after the consumer has agreed
    /// to a drop. Discard a failed item without losing its successful siblings.
    func materialize(_ write: (Entry, URL) -> Bool) -> (directory: URL?, files: [URL]) {
        guard !entries.isEmpty, let directory = try? TransferStaging.create(.inbound) else { return (nil, []) }
        var paths: [URL] = []
        for entry in entries {
            let file = directory.appendingPathComponent(entry.name)
            if write(entry, file) { paths.append(file) }
            else { try? FileManager.default.removeItem(at: file) }
        }
        guard paths.isEmpty else { return (directory, paths) }
        try? FileManager.default.removeItem(at: directory)
        return (nil, [])
    }
    #endif
}

extension Win32DropSession {
    /// An OLE DROPDESCRIPTION has two fixed MAX_PATH fields. Cut only at
    /// scalar boundaries and discard embedded NULs instead of hiding suffixes.
    internal static func descriptionField(_ text: String, capacity: Int = 260) -> [UInt16] {
        guard capacity > 0 else { return [] }
        var units: [UInt16] = []
        units.reserveCapacity(capacity)
        for scalar in text.unicodeScalars where scalar.value != 0 {
            guard units.count + scalar.utf16.count < capacity else { break }
            units.append(contentsOf: scalar.utf16)
        }
        units.append(0)
        return units
    }

    internal static func imageType(_ kind: DropDescriptionKind) -> Int32 {
        switch kind {
        case .none: 0
        case .copy: 1
        case .move: 2
        case .link: 4
        case .label: 6
        case .warning: 7
        case .noImage: 8
        }
    }
}

#if !os(WASI)
/// FileContents can be queried from a background OLE thread, more than once
/// and out of order. Advertising a descriptor alone never calls the writer.
internal final class Win32PromiseWriter: @unchecked Sendable {
    let promises: [PromisedFile]
    let names: [String]

    private let lock = NSLock()
    private var directory: URL?
    private var active = 0
    private var finished = false

    init(_ promises: [PromisedFile]) {
        self.promises = promises
        self.names = PromisedFile.uniqueNames(promises.map(\.name))
    }

    func materialize(_ index: Int) throws -> URL {
        guard promises.indices.contains(index) else { throw CocoaError(.fileReadInvalidFileName) }
        let file = try lock.withLock {
            guard !finished else { throw CocoaError(.userCancelled) }
            let base = try directory ?? TransferStaging.create(.outbound)
            directory = base
            active += 1
            return base.appendingPathComponent(names[index])
        }
        defer {
            lock.withLock {
                active -= 1
                if finished { removeFiles() }
            }
        }
        try promises[index].fulfill(to: file)
        return file
    }

    /// EndOperation may run before the consumer closes the last IStream. Keep
    /// the directory for one more removal attempt at Release in that case.
    func cleanup() {
        lock.withLock {
            finished = true
            removeFiles()
        }
    }

    private func removeFiles() {
        guard active == 0, let directory else { return }
        if (try? FileManager.default.removeItem(at: directory)) != nil {
            self.directory = nil
        }
    }

    deinit { cleanup() }
}
#endif
