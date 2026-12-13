import Foundation
import RunePsychoScriptDemo

@main
enum PsychoScriptBench {
    static func main() {
        let args = CommandLine.arguments
        let report = PanelBench.run(scale: args.contains("--smoke") ? .smoke : .native)
        if !args.contains("--json") { print(report) }
        print(report.json())
        if report.checks.contains(where: { !$0.ok }) { exit(1) }
    }
}
