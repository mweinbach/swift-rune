import Rune
import RunePsychoScriptDemo

@main
public enum RunePsychoScriptPanelApp {
    public static func makeSpec() -> AppSpec<PanelState> { PanelState.spec() }
    public static func main() { RuneApp.runOrExit(makeSpec()) }
}
