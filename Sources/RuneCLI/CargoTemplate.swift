import Foundation

/// A Cargo workspace uses the same source template and hot profile as
/// rune-cli. A Swift checkout instead receives the SwiftPM template.
extension ProjectScaffold {
    func cargoFiles() -> [(String, String)] {
        [
            ("Cargo.toml", cargoManifest),
            ("src/main.rs", rustMain),
            ("src/view.rs", Self.rustView),
        ]
    }

    var cargoManifest: String {
        func spec(_ path: String) -> String {
            switch source {
            case .path(let checkout):
                let directory = checkout.appendingPathComponent(path).path.replacingOccurrences(of: "\\", with: "/")
                return "{ path = \(ProjectTOML.quote(directory)) }"
            case .git(let url, let revision):
                let version = revision.map { "rev = \(ProjectTOML.quote($0))" } ?? "branch = \"dev\""
                return "{ git = \(ProjectTOML.quote(url)), \(version) }"
            }
        }
        var manifest = """
        [package]
        name = "\(packageName)"
        version = "0.1.0"
        edition = "2024"

        [features]
        hot = ["rune/hot"]

        [dependencies]
        rune = \(spec("crates/rune"))


        """
        switch source {
        case .git(_, let revision):
            if revision == nil {
                manifest += "# Tip: pin a specific `dev` commit with `rev = \"<sha>\"` so builds stay reproducible.\n"
            }
            manifest += "# Cargo does not inherit [patch.crates-io] from dependencies; keep these on the same URL and rev as `rune`.\n"
        case .path:
            manifest += "# Cargo does not inherit [patch.crates-io] from dependencies; match Rune's root Cargo.toml.\n"
        }
        manifest += "[patch.crates-io]\n"
        for patch in patches { manifest += "\(ProjectTOML.key(patch)) = \(spec("vendor/" + patch))\n" }
        return manifest + """

        [profile.rune-hot]
        inherits = "dev"
        debug = 0
        incremental = true

        [profile.rune-hot.package.png]
        opt-level = 3

        [profile.rune-hot.package.fdeflate]
        opt-level = 3

        """
    }

    private var rustMain: String {
        """
        #![forbid(unsafe_code)]

        mod view;

        use rune::AppSpec;

        #[derive(Default)]
        pub struct State {
            pub on: bool,
        }

        fn main() {
            rune::run(AppSpec::<State> {
                scenes: &[("on", |s| s.on = true)],
                ..AppSpec::new("\(title)", (360.0, 220.0), State::default, view::view)
            });
        }

        #[cfg(test)]
        mod tests {
            use super::*;
            use rune::{Env, Runtime};

            #[test]
            fn tapping_the_switch_springs_the_knob_across() {
                let env = Env {
                    system_dark: true,
                    scale: 2.0,
                };
                let mut rt = Runtime::new(State::default(), view::view, (360.0, 220.0), env);
                rt.frame(0.0);
                let knob_x = |rt: &Runtime<State>| rt.presented("knob").unwrap().0[0];
                let off = knob_x(&rt);

                let (x, y) = rt.find("switch").unwrap();
                rt.pointer_down(x, y);
                rt.pointer_up(x, y);
                for _ in 0..6 {
                    rt.frame(1.0 / 60.0);
                }
                assert!(rt.state.on);
                let mid = knob_x(&rt);
                for _ in 0..60 {
                    rt.frame(1.0 / 60.0);
                }
                let on = knob_x(&rt);
                assert!(off < mid && mid < on, "knob travels: {off} -> {mid} -> {on}");
                assert!((on - off - 16.0).abs() < 0.01);
            }
        }

        """
    }

    private static let rustView = """
    //! View function for the app.
    //! Under `rune dev`, edits to function bodies in this file patch live without restarting.

    use rune::tok::{self, motion, type_};
    use rune::{Cx, El, col, el, text};

    use crate::State;

    pub fn view(s: &State, cx: &mut Cx<State>) -> El {
        let dark = cx.system_dark();
        let t = tok::theme(dark);

        let title = text(if s.on { "Lights on" } else { "Lights off" })
            .font(type_::TITLE)
            .color(t.text);

        let knob = el()
            .key("knob")
            .size(18.0, 18.0)
            .radius(9.0)
            .fill(t.knob)
            .absolute(if s.on { 18.0 } else { 2.0 }, 2.0);

        let switch = el()
            .key("switch")
            .role("switch")
            .label("Lights")
            .checked(s.on)
            .focusable(true)
            .size(38.0, 22.0)
            .radius(11.0)
            .fill(if s.on {
                tok::accent(0, dark)
            } else {
                t.control_off
            })
            .motion(motion::SNAPPY)
            .on_press(|s: &mut State| s.on = !s.on)
            .child(knob);

        col()
            .w_full()
            .h_full()
            .center()
            .gap(16.0)
            .fill(t.bg)
            .child(title)
            .child(switch)
    }

    """
}
