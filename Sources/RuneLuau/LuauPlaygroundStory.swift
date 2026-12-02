import Foundation
import Rune

/// State container for a live disk-watched Luau design story mounted inside `PlaygroundHost`.
public final class LuauStoryState: @unchecked Sendable {
    public let script: Script
    public let directory: URL
    public let entry: String
    private var wakerBound = false

    public init(name: String? = nil, directory: URL, entry: String = "init.luau", options: ScriptOptions = ScriptOptions()) {
        self.directory = directory
        self.entry = entry
        let initialSources = (try? Sources.fromDir(directory).entry(entry))
            ?? Sources().with(entry, "return function() return ui.text('Waiting for \(entry)...') end").entry(entry)
        let sc = Script(name: name ?? directory.lastPathComponent, sources: initialSources, options: options)
        try? sc.watch(directory)
        self.script = sc
    }

    public func ensureWaker(_ waker: Waker) {
        guard !wakerBound else { return }
        wakerBound = true
        script.setWaker(waker)
    }
}

extension PlaygroundHost {
    /// Mounts a disk-watched Luau design directory as a live sub-5 ms hot-reloading story inside `PlaygroundHost`.
    @discardableResult
    public func luauStory(
        _ path: String,
        directory: URL,
        entry: String = "init.luau",
        options: ScriptOptions = ScriptOptions()
    ) -> Self {
        var s = Story<LuauStoryState>(
            path: path,
            { LuauStoryState(directory: directory, entry: entry, options: options) },
            { state, cx in
                state.ensureWaker(cx.waker)
                return state.script.view(cx)
            }
        )
        s.pollHook = { state, now, play in
            state.script.poll(now: now, tx: &play.tx)
        }
        return story(s)
    }
}
