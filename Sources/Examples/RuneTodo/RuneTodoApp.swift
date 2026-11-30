import Foundation
import Rune
import RuneMotion

public struct TodoItem: Equatable, Sendable {
    public var id: Int
    public var title: String
    public var done: Bool

    public init(id: Int, title: String, done: Bool) {
        self.id = id
        self.title = title
        self.done = done
    }
}

public struct TodoState: Sendable {
    public var todos: [TodoItem]
    public var next: Int
    public var timed: Bool

    public init(timed: Bool = false) {
        let titles = ["Write the view", "Run it headless", "Ship it"]
        self.todos = titles.enumerated().map { id, title in
            TodoItem(id: id, title: title, done: id == 0)
        }
        self.next = 3
        self.timed = timed
    }
}

public func todoProgress(_ done: Int, _ total: Int, timed: Bool = false, _ t: ThemeTokens) -> El<TodoState> {
    let width: Float = 312.0 * Float(done) / Float(max(1, total))
    let baseBar: El<TodoState> = el()
        .key("bar")
        .w(width)
        .h(4)
        .rounded(2)
        .bg(Tok.accent(0, dark: true))
    let bar: El<TodoState> = timed
        ? baseBar.frameMotion(.tween(duration: 0.24, easing: .easeOut))
        : baseBar.animateLayout(LayoutAnim(spring: Spring(duration: 0.4, bounce: 0.2)))
    return el()
        .key("track")
        .wFull()
        .h(4)
        .rounded(2)
        .bg(t.controlOff)
        .child(bar)
}

public func todoView(_ s: TodoState, _ cx: inout Cx<TodoState>) -> El<TodoState> {
    let t = Tok.theme(dark: true)
    var list: El<TodoState> = col().key("list").gap(4)
    for todo in s.todos {
        let id = todo.id
        var check: El<TodoState> = el()
            .key("check")
            .size(16, 16)
            .rounded(8)
            .bg(todo.done ? Tok.accent(0, dark: true) : t.controlOff)
            .onClick { state in
                if let idx = state.todos.firstIndex(where: { $0.id == id }) {
                    state.todos[idx].done.toggle()
                }
            }
        if s.timed {
            check = check
                .press(t.text.alpha(0.15))
                .pressScale(0.92)
                .pressMotion(
                    .tween(duration: 0.10, easing: .easeOut),
                    .tween(duration: 0.14, easing: .easeOut)
                )
        }
        let title: El<TodoState> = text(todo.title)
            .font(Tok.Typography.body)
            .grow(1)
            .color(todo.done ? t.textSecondary : t.text)
        let remove: El<TodoState> = text("Remove")
            .font(Tok.Typography.label)
            .color(t.textSecondary)
            .onClick { state in
                state.todos.removeAll { $0.id == id }
            }
        var item: El<TodoState> = row()
            .key("todo-\(id)")
            .h(36)
            .px(12)
            .gap(12)
            .centerY()
            .rounded(Tok.Radius.sm)
            .bg(t.card)
            .child(check)
            .child(title)
            .child(remove)
        if s.timed {
            item = item
                .transition(.opacity)
                .transitionMotion(
                    .tween(duration: 0.20, easing: .easeOut),
                    .tween(duration: 0.18, easing: .easeOut)
                )
        }
        list = list.child(item)
    }

    var add: El<TodoState> = text("Add a todo")
        .key("add")
        .font(Tok.Typography.label)
        .color(Tok.accent(0, dark: true))
        .onClick { state in
            state.todos.append(TodoItem(id: state.next, title: "Todo \(state.next + 1)", done: false))
            state.next += 1
        }
    if s.timed {
        add = add
            .pressScale(0.96)
            .pressMotion(
                .tween(duration: 0.10, easing: .easeOut),
                .tween(duration: 0.14, easing: .easeOut)
            )
    }

    let curves: El<TodoState> = text("Timed curves")
        .key("curves")
        .font(Tok.Typography.label)
        .color(s.timed ? Tok.accent(0, dark: true) : t.textSecondary)
        .onClick { state in state.timed.toggle() }

    let footer: El<TodoState> = row()
        .wFull()
        .justifyBetween()
        .centerY()
        .child(add)
        .child(curves)

    let done = s.todos.filter(\.done).count
    return col()
        .wFull()
        .hFull()
        .p(24)
        .gap(12)
        .bg(t.bg)
        .child(todoProgress(done, s.todos.count, timed: s.timed, t))
        .child(list.scroll(ScrollSpec.stickBottom()).shrink(1).minH(0))
        .child(footer)
}

@main
public enum RuneTodoApp {
    public static func makeSpec() -> AppSpec<TodoState> {
        AppSpec<TodoState>(
            title: "Todo",
            size: Vec2(360, 240),
            state: TodoState(),
            view: todoView
        )
        .scene("default") { _ in }
        .scene("timed") { $0.timed = true }
    }

    public static func main() throws {
        try RuneApp.run(makeSpec())
    }
}
