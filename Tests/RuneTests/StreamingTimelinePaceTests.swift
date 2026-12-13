import RuneMotion
import Testing
@testable import Rune

@Suite("Streaming a reply into a pinned timeline")
struct StreamingTimelinePaceTests {
    private let words = """
        the follower keeps pace with whatever arrives, so a slow reply creeps steadily and a \
        fast one keeps up without kicking for each line; words fade in under the edge as they \
        come, and nothing stops dead until the stream pauses.
        """.split(separator: " ")

    enum Pace: String, CaseIterable {
        case slow, slowWide, medium, fast, bursty

        var arrivals: [Double] {
            switch self {
            case .slow, .slowWide:
                return (0..<160).map { Double($0) * 0.3 }
            case .medium:
                return (0..<160).map { Double($0) * 0.05 }
            case .fast:
                return (0..<160).map { Double($0 / 6) / 60 }
            case .bursty:
                var seed: UInt32 = 7
                func random() -> Double {
                    seed = seed &* 1_103_515_245 &+ 12_345
                    return Double(seed >> 16) / 65536
                }
                var t: Double = 0
                var times: [Double] = []
                while times.count < 160 {
                    for _ in 0..<(4 + Int(random() * 9)) {
                        times.append(t)
                        t += 0.012
                    }
                    t += 0.1 + random() * 0.8
                }
                return Array(times.prefix(160))
            }
        }
    }

    private struct Chat {
        var text = ""
        var streaming = true
    }

    @Test(arguments: Pace.allCases)
    func timelineKeepsClimbingBetweenWordsAndLandsPromptly(pace: Pace) throws {
        let arrivals = pace.arrivals
        let width: Float = pace == .slowWide ? 1000 : 420
        let rt = Runtime<Chat>(state: Chat(), viewport: Vec2(width, 400), pixelScale: 2) { chat, _ in
            let stack: El<Chat> = col().key("stack").wFull().growth()
                .children((0..<12).map { i in el().key("r\(i)").wFull().h(60) })
                .child(col().key("reply").wFull().streaming(chat.streaming)
                    .child(text(chat.text).wrapText().wFull().reveal(wordFade: 0.18)))
            return col().wFull().hFull()
                .child(col().key("scroll").wFull().grow(1).shrink().scrollY(stickBottom: true).child(stack))
        }
        _ = rt.frame(at: 0)
        _ = rt.frame(at: 0.5)
        let key = "growth:" + (try #require(rt.element(byKey: "reply")).path)
        var next = 0
        var heights: [Float] = []
        var lags: [Float] = []
        var mismatches: [String] = []
        var t = 0.0
        let end = try #require(arrivals.last)
        while t < end + 1.5 {
            t += 1.0 / 120
            let newWords = next < arrivals.count && arrivals[next] <= t
            if newWords {
                rt.update(at: rt.currentTime) { chat, _ in
                    while next < arrivals.count && arrivals[next] <= t {
                        if !chat.text.isEmpty { chat.text += " " }
                        chat.text += words[next % words.count]
                        next += 1
                    }
                    chat.streaming = next < arrivals.count
                }
                _ = rt.frame(at: t + 0.5)
            } else {
                // Between arrivals the text and layout are unchanged. Advance the real
                // growth integrator at 120 Hz without repainting the same paragraph.
                _ = rt.advanceGrowthRows(at: t + 0.5, headers: [:], markRelayoutDirty: false)
            }
            guard let track = rt.growthRows[key]?.track else {
                Issue.record("Missing reply row")
                return
            }
            let height = (track.h * 128).rounded() / 128
            heights.append(height)
            lags.append(track.target - track.h)
            if newWords {
                let first = try #require(rt.element(byKey: "r0"))
                if abs(first.rect[1] + 320 + height) > 0.05 {
                    mismatches.append("step \(heights.count) top \(first.rect[1]) row \(height)")
                }
            }
        }
        #expect(mismatches.isEmpty, "\(mismatches.prefix(3))")
        let steps = zip(heights.dropFirst(), heights).map(-)
        let first = try #require(steps.firstIndex { $0 > 0.02 })
        let last = Int(end * 120)
        let stalls = (first..<last).filter { k in
            k > first && steps[k - 1] < 0.005 && steps[k] < 0.005
        }
        #expect(stalls.isEmpty, "Quiet pairs at \(stalls.prefix(6))")
        if pace != .fast {
            let most = lags.max() ?? 0
            #expect(most < 20)
        }
        let landed = lags[(last + 60)...].max() ?? 0
        #expect(landed < 0.05)
    }
}
