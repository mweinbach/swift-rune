import Foundation
import RuneMotion
import Testing
@testable import Rune

@Suite("Browser file transfer")
struct WebFileTransportTests {
    private func next(_ transport: WebFileTransport) async throws -> WebFileTransport.Request {
        for _ in 0..<10_000 {
            if let request = transport.next() { return request }
            await Task.yield()
        }
        return try #require(transport.next())
    }

    @Test func duplicateClaimsAndUnclaimedFilesDoNotLeak() throws {
        let transport = WebFileTransport()
        let registry = WebFileRegistry()
        #expect(!registry.offerBrowser(id: 0, transport: transport))
        #expect(registry.offerBrowser(id: 4, transport: transport))
        #expect(!registry.offerBrowser(id: 4, transport: transport))
        #expect(!registry.settleBrowser(id: 4))
        #expect(!registry.claim(id: 4))
        #expect(registry.offerBrowser(id: 4, transport: transport))
        let descriptor = WebFileDescriptor(id: 4, name: "image", type: "image/png", size: 12)
        var files = WebFile.fromEvent([descriptor, descriptor], registry: registry, requireClaim: true)
        #expect(files.count == 1)
        #expect(registry.settleBrowser(id: 4))
        #expect(!transport.canStart)
        files.removeAll()
        let release = try #require(transport.next())
        #expect(release.operation == .release && release.file == 4)
        #expect(!registry.settleBrowser(id: 4))
        #expect(!transport.canStart)
    }

    @Test func readsCheckDescriptorAndReplySizesAndConsumeTicketsOnce() async throws {
        let transport = WebFileTransport()
        let registry = WebFileRegistry()
        #expect(registry.offerBrowser(id: 7, transport: transport))
        let descriptor = WebFileDescriptor(id: 7, name: "file", size: 3)
        let files = WebFile.fromEvent([descriptor], registry: registry, requireClaim: true)
        #expect(registry.settleBrowser(id: 7))
        let file = try #require(files.first)
        #expect(await file.read(max: 2) == nil)
        #expect(!transport.canStart)
        let valid = Task { await file.read(max: 3) }
        let first = try await next(transport)
        #expect(first.operation == .read && first.file == 7 && first.limit == 3)
        #expect(first.packet.count == 16)
        #expect(transport.finish(ticket: first.ticket, ok: true, length: 3) { Data([1, 2, 3]) })
        #expect(!transport.finish(ticket: first.ticket, ok: true, length: 3) { Data([4, 5, 6]) })
        #expect(await valid.value == Data([1, 2, 3]))
        let oversized = Task { await file.read(max: 3) }
        let second = try await next(transport)
        var readBuffer = false
        _ = transport.finish(ticket: second.ticket, ok: true, length: 4) {
            readBuffer = true
            return Data([1, 2, 3, 4])
        }
        #expect(!readBuffer)
        #expect(await oversized.value == nil)
    }

    @Test func taggedHandlesSupportAsynchronousWritesAndTeardownCancelsOutstandingReads() async throws {
        let transport = WebFileTransport()
        let registry = WebFileRegistry()
        #expect(registry.offerBrowser(id: 9, transport: transport))
        #expect(registry.claim(id: 9))
        #expect(registry.settleBrowser(id: 9))
        let file = RuneFileHandle.fromWeb(id: 9, name: "new.bin", registry: registry).withMime("application/octet-stream")
        let write = Task { try await file.write(Data([9, 8, 7])) }
        let command = try await next(transport)
        #expect(command.operation == .write && command.payload == Data([9, 8, 7]))
        #expect(command.packet.suffix(3) == Data([9, 8, 7]))
        #expect(transport.finish(ticket: command.ticket, ok: true, length: 0) { Data() })
        try await write.value
        let read = Task { try await file.read() }
        let pending = try await next(transport)
        #expect(pending.operation == .read && pending.ticket != command.ticket)
        transport.reset()
        if case .failure(let error) = await read.result {
            #expect(error is CancellationError)
        } else {
            Issue.record("disposal must fail the outstanding read")
        }
        #expect(!transport.finish(ticket: pending.ticket, ok: true, length: 0) { Data() })
    }

    @Test @MainActor func browserSessionRoutesNumericPickerIDsAndRefusesPathOnlyDialogs() throws {
        struct State { var names: [String] = []; var failure: String? }
        let host = WebAppHost(spec: AppSpec(title: "Picker", size: Vec2(120, 80), state: State()) { _, _ in el() })
        let session = WebBrowserSession(host)
        _ = host.runtime.frame(at: 0)
        host.runtime.update(at: 0.01) { _, tx in
            tx.pickFiles(FileDialogOptions(title: "Read").filter("Text", extensions: ["txt"])) {
                (state: inout State, answer, _) in
                state.names = (try? answer.get())?.map(\.name) ?? []
            }
        }
        let data = try #require(session.takeFileDialogRequests())
        let requests = try JSONDecoder().decode([WebFileDialogRequest].self, from: data)
        let request = try #require(requests.first)
        #expect(request.multiple && request.title == "Read" && request.kind == "open")
        #expect(session.takeFileDialogRequests() == nil)
        let response: [String: Any] = [
            "kind": "fileDialog", "id": request.id,
            "files": [["id": 8120, "name": "a.txt", "size": 15], ["id": 8121, "name": "b.txt", "size": 30]]
        ]
        let payload = try JSONSerialization.data(withJSONObject: response)
        #expect(session.send(payload, at: 0.02))
        #expect(!session.send(payload, at: 0.03))
        _ = host.runtime.frame(at: 0.04)
        #expect(host.runtime.state.names == ["a.txt", "b.txt"])
        host.runtime.update(at: 0.05) { _, tx in
            tx.openFile { (state: inout State, answer, _) in
                if case .failure(let error) = answer { state.failure = error.message }
            }
        }
        #expect(session.takeFileDialogRequests() == nil)
        _ = host.runtime.frame(at: 0.06)
        #expect(host.runtime.state.failure == WebFileDialogBridge.unsupportedMessage)
    }
}

extension WebFileTransportTests {
    @Test func largeFileReadsOnlyTransferTheRequestedSlice() async throws {
        let transport = WebFileTransport()
        let registry = WebFileRegistry()
        #expect(registry.offerBrowser(id: 91, transport: transport))
        #expect(registry.claim(id: 91))
        #expect(registry.settleBrowser(id: 91))
        let handle = RuneFileHandle.fromWeb(id: 91, name: "large", registry: registry).withMime("video/mp4")
        let offset: UInt64 = (1 << 32) + 13
        #expect(try await handle.readRange(offset: offset, length: 0).isEmpty)
        #expect(!transport.canStart)
        let read = Task { try await handle.readRange(offset: offset, length: 4) }
        let request = try await next(transport)
        #expect(request.operation == .readRange && request.file == 91 && request.limit == 4)
        #expect(request.packet.count == 24)
        #expect(Array(request.packet.suffix(8)) == [13, 0, 0, 0, 1, 0, 0, 0])
        #expect(transport.finish(ticket: request.ticket, ok: true, length: 3) { Data([3, 2, 1]) })
        #expect(try await read.value == Data([3, 2, 1]))
        let tooLong = Task { try await handle.readRange(offset: 1, length: 1) }
        let second = try await next(transport)
        _ = transport.finish(ticket: second.ticket, ok: true, length: 2) {
            Issue.record("oversized response must be rejected before copying")
            return Data([0, 0])
        }
        await #expect(throws: (any Error).self) { try await tooLong.value }
    }

    @Test func webRangeLoaderChecksBothSafeEndpoints() throws {
        let safe = (UInt64(1) << 53) - 1
        let registry = WebFileRegistry()
        registry.register(id: 92, name: "movie", size: safe, loader: { _ in nil }, rangeLoader: {
            offset, length in
            offset == safe - 16 && length == 16 ? Data(count: 16) : nil
        })
        let handle = RuneFileHandle.fromWeb(id: 92, name: "movie", registry: registry)
        #expect(try handle.readRangeBytes(offset: safe, length: 0).isEmpty)
        #expect(try handle.readRangeBytes(offset: safe - 16, length: 16).count == 16)
        for (offset, length) in [(safe + 1, 0), (safe - 4, 8), (UInt64.max, 1), (0, Int.max)] {
            #expect(throws: FileDialogError.self) { try handle.readRangeBytes(offset: offset, length: length) }
        }
    }
}
