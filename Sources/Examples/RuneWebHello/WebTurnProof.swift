import Rune

extension WebHelloProofs {
    private struct TurnState {
        var redirects = 0
        var revision = 0
    }

    /// Tests/Browser/turns-wasi.html reads these markers from the WASI pipe.
    /// They deliberately observe the Swift callbacks, not JS event dispatch.
    private static func turnControl(_ key: String) -> El<TurnState> {
        el().key(key).size(80, 40).role(.button).focusable()
            .onFocusChange { _, focused, _ in
                if focused { RuneStandardIO.output("focus \(key)\n") }
            }
            .onPress { state, _ in state.revision += 1 }
    }

    @MainActor static func runWebTurns(arguments: [String]) throws {
        let queue: Queue<Int> = RuneTask.queue(name: "startup-queue") { index in
            RuneStandardIO.output("received \(index)\n")
            return index == 2 ? .break : .continue
        }
        for index in 0...3 { queue.send(index) }
        try RuneTask.spawnBackground(name: "startup-background") {
            RuneStandardIO.output("background\n")
        }

        let shared = WebIsland<TurnState>("sibling") { state, _ in
            turnControl("third").bg(state.revision == 0 ? .white : .black)
        }
        .size(Vec2(80, 40)).preserveHostFocus()
        .onFocusExit { _, cause, _ in
            RuneStandardIO.output("sibling \(cause.rawValue)\n")
        }
        .onFrameDrawn { rt in
            RuneStandardIO.output("sibling drawn \(rt.state.revision)\n")
        }

        var root = App(title: "Web turns", size: Vec2(160, 40), state: TurnState()) { _, _ in
            row().sizeFull().child(turnControl("first")).child(turnControl("second"))
        }
        .canvasId("primary").preserveHostFocus().tabVisitsControls(true)
        .onFocusExit { state, cause, tx in
            RuneStandardIO.output("primary \(cause.rawValue)\n")
            if cause == .escape && state.redirects == 0 {
                state.redirects += 1
                tx.focus("second", ring: true)
            }
        }
        .args(arguments)
        _ = root.webIslandWith(shared)
        let duplicate = root.webIslandWith(shared)
        let missing = root.webIsland("no-canvas") { _, _ in el().sizeFull() }
        root.handle().update { state, _ in
            state.revision = 1
            RuneStandardIO.output("startup update\n")
        }
        try root.onFrameDrawn { _ in
            if let reason = duplicate.mountError { RuneStandardIO.output("duplicate \(reason)\n") }
            if let reason = missing.mountError { RuneStandardIO.output("missing \(reason)\n") }
        }.run()
    }
}
