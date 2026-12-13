import Foundation

internal typealias HostedLinkReply = (Result<Void, OpenUrlError>) -> Void
internal typealias HostedLinkLaunch = (OpenUrlRequest, @escaping HostedLinkReply) -> Void

extension Runtime {
    /// External launches can outlive the native window. Keep the launch
    /// queue intact but release callbacks that can no longer run a turn.
    func retireHostedLinkReplies() {
        sync2921.inFlightOpenUrlThen.removeAll()
    }

    #if os(Linux)
    func flushWaylandLinks(using launcher: WaylandExternalLinkLauncher, allowReplies: Bool) {
        if !allowReplies { retireHostedLinkReplies() }
        launcher.flush(queued: flushHostedLinks)
    }
    #endif

    /// Drain a snapshot so a callback that opens another URL cannot recursively
    /// enter the native event pump. Delayed Wayland tokens retain only an ID
    /// and weak reference to the owning runtime.
    internal func flushHostedLinks(launch: HostedLinkLaunch) {
        guard !OffscreenScope.dialogsSuppressed, !urlOpener.headless else { return }
        for (id, link) in takeOpenUrlThenRequests() {
            launch(link) { [weak self] result in
                if case .failure(let error) = result {
                    let message = "rune: open_url(\(link.logURL)): \(error)\n"
                    FileHandle.standardError.write(Data(message.utf8))
                }
                if id != 0 { self?.resolveOpenUrlThen(id, result: result) }
            }
        }
    }
}

#if os(macOS) || os(Windows) || os(Linux)
internal protocol DesktopLinkRuntime {
    func flushDesktopLinksAndPaths()
}

extension Runtime: DesktopLinkRuntime {
    internal func flushDesktopLinksAndPaths() {
        flushDesktopLinksAndPaths(deferLaunch: nil)
    }

    internal func flushDesktopLinksAndPaths(
        deferLaunch: ((OpenUrlRequest, @escaping HostedLinkReply) -> Bool)?
    ) {
        guard !OffscreenScope.dialogsSuppressed, !urlOpener.headless else { return }
        let paths = takePathRequests()
        flushHostedLinks { link, reply in
            if deferLaunch?(link, reply) == true { return }
            do {
                _ = try urlOpener.openValidated(link)
                reply(.success(()))
            } catch let error as OpenUrlError {
                reply(.failure(error))
            } catch {
                reply(.failure(.failed("the desktop could not open this link")))
            }
        }
        if !paths.isEmpty { OpenPathDispatcher(headless: false).dispatch(paths) }
    }
}
#endif
