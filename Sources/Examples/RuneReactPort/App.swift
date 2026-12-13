import Rune

@main
public enum RuneReactPortApp {
    public static func makeApp(delay: Duration = .milliseconds(80)) -> App<InboxState> {
        let initial = InboxState(delay: delay)
        let loader = initial.loader
        let app = App(title: "Inbox — React Port", size: Vec2(920, 620), state: initial, view: inboxView)
            .strictKeys(true)
            .setup { waker in loader.setWaker { waker.wake() } }
            .poll { state, _, tx in state.poll(&tx) }
            .scene("loading") { state, _ in state.scene(.loading) }
            .scene("loaded") { state, _ in state.scene(.ready(InboxState.seedItems)) }
            .scene("error") { state, _ in state.scene(.error(InboxState.serviceError)) }
            .scene("modal") { state, _ in
                state.scene(.ready(InboxState.seedItems))
                state.openModal()
            }
        let handle = app.handle()
        return app.onReady { _ in
            handle.update { state, tx in
                tx.instant()
                state.beginLoad()
            }
        }
    }

    public static func makeSpec() -> AppSpec<InboxState> { makeApp().intoSpec() }
    public static func main() { makeApp().runOrExit() }
}
