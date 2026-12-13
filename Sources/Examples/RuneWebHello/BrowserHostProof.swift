import Rune

extension WebHelloProofs {
    struct BrowserHostState {
        var edit = TextEdit("")
        var hiddenPolls = 0
        var returned = false
        var recovered = false
    }

    /// A real WASI reactor used by Tests/Browser/browser-host-wasi.html.
    static func makeBrowserHostProofApp(arguments: [String]) -> App<BrowserHostState> {
        let slot = NativeView()
        #if os(WASI) && RUNE_BROWSER_TEXT
        _ = slot.attachElement(id: "hosted-control")
        #endif
        return App(title: "Browser host", size: Vec2(300, 160), state: BrowserHostState()) { state, cx in
            let active = cx.currentURL()?.hasSuffix("#next") == true
            let native: El<BrowserHostState> = el().key("hosted").absolute(x: 10, y: 10)
                .size(120, 60).rounded(10).nativeView(slot)
            let draft: El<BrowserHostState> = textInput(key: "draft", \.edit)
                .absolute(x: 150, y: 10).size(135, 55).singleLine().enterKeyHint(.send)
            var root: El<BrowserHostState> = el().sizeFull().bg(.white)
                .child(native).child(draft)
                .child(el().key("push").absolute(x: 10, y: 90).size(120, 50).bg(.black)
                    .onPress { _, tx in
                        try? tx.pushURL("#next")
                        tx.setConfirmLeave(true)
                    })
                .child(el().key("panic").absolute(x: 150, y: 90).size(135, 50).bg(.black)
                    .onPress { _, tx in tx.reportPanic("browser-host-proof") })
            if active {
                root = root.child(el().key("cover").absolute(x: 25, y: 20).size(40, 25)
                    .bg(.black).rounded(4).instantChanges())
            }
            if state.returned && state.recovered {
                root = root.child(el().absolute(x: 0, y: 0).size(145, 80).bg(.black).instantChanges())
            }
            return root
        }
        .tabVisitsControls(true)
        .poll { state, _, tx in
            if !tx.windowVisible() {
                state.hiddenPolls += 1
                if state.hiddenPolls == 1 { tx.wakeAtUnix(tx.unixMS() + 80) }
                if state.hiddenPolls == 2 { tx.setTitle("Hidden timer fired") }
            }
            return false
        }
        .onClockChange { _, kind, tx in
            if kind == .timeZoneChanged { tx.setTitle("Time zone changed") }
        }
        .onURLChange { state, url, tx in
            state.returned = !url.hasSuffix("#next")
            if state.returned { tx.setConfirmLeave(false) }
        }
        .recoverPanics(true)
        .onPanic { state, _, tx in
            state.recovered = true
            tx.recoverPanic()
        }
        .args(arguments)
    }
}
