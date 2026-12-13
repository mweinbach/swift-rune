import RuneKit

public typealias Select<State> = Headless.Select<State>
public typealias SelectOption = RuneKit.SelectOption
public typealias SelectOptionState = RuneKit.SelectOptionState
public typealias SelectPhase = RuneKit.SelectPhase
public typealias SelectEvent = RuneKit.SelectEvent
public typealias SelectState = RuneKit.SelectState
public typealias ItemHandler = Headless.ItemHandler
public typealias StrHandler = Headless.StrHandler

public func selectOptionKey(_ key: String, _ id: String) -> String {
    RuneKit.selectOptionKey(key, id)
}

public func stepSelectOption(_ options: [(String, Bool)], current: String?, down: Bool) -> String? {
    RuneKit.stepSelectOption(options, current: current, down: down)
}
