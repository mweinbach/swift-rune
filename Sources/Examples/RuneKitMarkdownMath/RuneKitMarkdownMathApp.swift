import Foundation
import Rune
import RuneKit

/// Inline and display math in Markdown (`crates/rune-kit/examples/markdown_math.rs`):
/// equations sit on the text's baseline in paragraphs, headings, lists and tables, prices and
/// shell variables stay text, and TeX that fails shows its source.
public struct MarkdownMathState: Sendable {
    public var math: KitMath.Client

    public init(math: KitMath.Client = KitMath.Client()) {
        self.math = math
    }
}

@main
public enum RuneKitMarkdownMathApp {
    public static let sampleDoc: String = #"""
## Euler's $e^{i\pi} + 1 = 0$

Using math.exp(x) computes $e^x$, where $e \approx 2.71828$ (Euler's number). For logits $z_i$, softmax is $\frac{e^{z_i}}{\sum_j e^{z_j}}$, and costs stay at $0.60 to $12.50 with $HOME unchanged.

- A sum $\sum_{k=1}^{n} k = \frac{n(n+1)}{2}$ in a list item
- Sub and superscripts: $x_1^2 + x_2^2 = r^2$, and \(\sqrt{a^2 + b^2}\)
- Shell stays shell: `echo $HOME` and $5.00/$6.00

> A long quoted line wraps around its math: the area $A = \pi r^2$, the volume $V = \frac{4}{3}\pi r^3$, and the series $\sum_{n=0}^{\infty} \frac{x^n}{n!} = e^x$ all stay whole.

| Quantity | Value |
|---|---|
| Golden ratio | $\varphi = \frac{1 + \sqrt{5}}{2}$ |
| Broken TeX | $\notacommand{x}$ |

$$
\int_0^\infty e^{-x^2}\,dx = \frac{\sqrt{\pi}}{2}
$$
"""#

    public static func view(_ s: MarkdownMathState, _ cx: inout Cx<MarkdownMathState>) -> El<MarkdownMathState> {
        let k = Kit.neutral(dark: cx.systemDark)
        return col()
            .wFull()
            .hFull()
            .bg(k.c.page)
            .child(
                col()
                    .wFull()
                    .hFull()
                    .scroll(stickBottom: false)
                    .child(
                        col()
                            .wFull()
                            .p(24.0)
                            .child(MarkdownView<MarkdownMathState>(sampleDoc).build(k))
                    )
            )
    }

    public static func makeApp() -> App<MarkdownMathState> {
        let client = KitMath.Client()
        return App(
            "Math",
            size: Vec2(640.0, 760.0),
            init: { MarkdownMathState(math: client) },
            view: view
        )
        .setup { waker in
            client.setWaker(waker)
        }
        .poll { state, _, _ in
            state.math.changed()
        }
    }

    public static func main() throws {
        try makeApp().run()
    }
}
