import Foundation
import Rune
import RuneLuau

/// Port of `examples/luau-panel`: a Rune app hosting a Luau script (`scripts/panel`) with
/// a header, `task.wait` pulse, `@rune/signal`, and a 1,000-row `ui.virtualList`.
public struct LuauPanelState {
    public var script: Script
    public var surfaceName: String = "render"

    public static func embeddedSources() -> Sources {
        Sources()
            .with("init.luau", initLuauSource)
            .with("rows.luau", rowsLuauSource)
            .with("showcase.luau", showcaseLuauSource)
    }

    /// Writes the embedded `init.luau`, `rows.luau`, and `showcase.luau` scripts into `directory`
    /// so designers can edit them live on disk with `--hot-script <DIR>`.
    public static func exportEmbeddedScripts(to directory: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try initLuauSource.write(to: directory.appendingPathComponent("init.luau"), atomically: true, encoding: .utf8)
        try rowsLuauSource.write(to: directory.appendingPathComponent("rows.luau"), atomically: true, encoding: .utf8)
        try showcaseLuauSource.write(to: directory.appendingPathComponent("showcase.luau"), atomically: true, encoding: .utf8)
    }

    /// Loads and live-watches a Luau script directory on disk with sub-5 ms hot reload.
    public static func fromDisk(directory: URL, entry: String = "init.luau") -> LuauPanelState {
        let options = ScriptOptions().onLog { level, line in
            RuneStandardIO.error("luau-panel \(level.rawValue): \(line)\n")
        }
        let sources = (try? Sources.fromDir(directory).entry(entry)) ?? embeddedSources()
        let script = Script(name: "panel", sources: sources, options: options)
        try? script.watch(directory)
        return LuauPanelState(script: script)
    }

    public static func initial(
        arguments: [String] = CommandLine.arguments,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> LuauPanelState {
        if let idx = arguments.firstIndex(of: "--export-scripts"), idx + 1 < arguments.count {
            let dir = URL(fileURLWithPath: arguments[idx + 1])
            try? exportEmbeddedScripts(to: dir)
            return fromDisk(directory: dir)
        }
        for flag in ["--hot-script", "--hot"] {
            if let idx = arguments.firstIndex(of: flag), idx + 1 < arguments.count {
                return fromDisk(directory: URL(fileURLWithPath: arguments[idx + 1]))
            }
        }
        if let envDir = environment["RUNE_HOT_SCRIPT"], !envDir.isEmpty {
            return fromDisk(directory: URL(fileURLWithPath: envDir))
        }
        let options = ScriptOptions().onLog { level, line in
            RuneStandardIO.error("luau-panel \(level.rawValue): \(line)\n")
        }
        let script = Script(name: "panel", sources: embeddedSources(), options: options)
        return LuauPanelState(script: script)
    }

    private static let rowsLuauSource = #"""
--!strict
local ui = require("@rune/ui")

export type Item = { id: number, name: string, size: number, done: boolean }

local NAMES = { "alpha", "bravo", "charlie", "delta", "echo", "foxtrot", "golf", "hotel", "india", "juliet" }

local function items(n: number): { Item }
	local out = table.create(n)
	for i = 1, n do
		out[i] = { id = i, name = `{NAMES[(i - 1) % #NAMES + 1]} {i}`, size = (i * 7919) % 1000, done = i % 3 == 0 }
	end
	return out
end

-- Reorders sizes deterministically for round `seed`.
local function shuffle(list: { Item }, seed: number)
	for i, item in list do
		item.size = (i * 7919 + seed * 104729) % 1000
	end
end

local function row(item: Item, selected: boolean, onPress: () -> ())
	return ui.row({
		key = item.id,
		w = "full",
		h = 28,
		px = 16,
		gap = 10,
		align = "center",
		fill = if selected then "control-off" else nil,
		hover = "hover",
		onPress = onPress,
	}, {
		ui.text(`#{item.id}`, { size = 11, mono = true, color = "text-secondary", w = 44 }),
		ui.text(item.name, { size = 13, grow = 1, truncate = true }),
		ui.box({ w = 100, h = 4, radius = 2, fill = "separator" }, {
			ui.box({ w = item.size / 10, h = 4, radius = 2, fill = ui.hex("#009fff") }),
		}),
		ui.text(if item.done then "done" else "open", {
			size = 11,
			color = if item.done then ui.hex("#30a46c") else "text-secondary",
			w = 36,
		}),
	})
end

local LABELS = {
	"Session", "Messages", "Provider", "Model", "Context limit", "Total tokens", "Usage", "Input tokens",
	"Output tokens", "Reasoning tokens", "Cache read", "Cache write", "User messages", "Assistant messages",
	"Total cost", "Created", "Last activity", "System prompt", "Tools", "Files",
}

-- Twenty label/value/bar rows, values computed per build as a stats tab's would be.
local function panel20(seed: number)
	local out = table.create(20)
	for i = 1, 20 do
		local value = (i * 7919 + seed * 31) % 100000
		out[i] = ui.row({ key = i, w = "full", h = 24, px = 16, gap = 8, align = "center" }, {
			ui.text(LABELS[i], { size = 12, color = "text-secondary", w = 140 }),
			ui.text(`{value // 1000},{string.format("%03d", value % 1000)}`, { size = 12, grow = 1, mono = true }),
			ui.box({ w = 80, h = 4, radius = 2, fill = "separator" }, {
				ui.box({ w = (value % 100) * 0.8, h = 4, radius = 2, fill = ui.hex("#009fff") }),
			}),
		})
	end
	return ui.col({ key = "panel20", w = "full", py = 8 }, out)
end

return {
	items = items,
	shuffle = shuffle,
	row = row,
	panel20 = panel20,
}
"""#

    private static let initLuauSource = #"""
--!strict
local ui = require("@rune/ui")
local rows = require("@self/rows")
local showcase = require("@self/showcase")

local state = {
	selected = 0,
	presses = 0,
	pulse = 0,
	pings = 0,
	shuffles = 0,
	tab = "list",
	pill = 1,
	cardSlot = 0,
	scrollY = 0,
	scrollMaxY = 0,
	scrollFy = 0,
}

local items = rows.items(1000)
local listVersion = 0
local headerVersion = 0
local pulsing: thread? = nil
local pinged = require("@rune/signal").new()

local function changed(list: boolean)
	headerVersion += 1
	if list then
		listVersion += 1
	end
end

pinged:Connect(function(n: number)
	state.pings = n
	changed(false)
end)

local function select(i: number)
	state.selected = i
	state.presses += 1
	changed(true)
end

local function pulse()
	if pulsing then
		task.cancel(pulsing)
	end
	pulsing = task.spawn(function()
		for step = 10, 0, -1 do
			state.pulse = step
			changed(false)
			task.wait(0.08)
		end
		pulsing = nil
	end)
end

local function button(key: string, label: string, onPress: () -> ())
	return ui.row({
		key = key,
		px = 10,
		py = 4,
		radius = 6,
		fill = "control-off",
		hover = "hover",
		press = "press",
		pressScale = 0.96,
		onPress = onPress,
	}, { ui.text(label, { size = 12, weight = "medium" }) })
end

local function header()
	local selected = if state.selected > 0 then `#{state.selected}` else "none"
	return ui.col({ key = "header", w = "full", px = 16, pt = 14, pb = 10, gap = 8 }, {
		ui.row({ w = "full", gap = 8, align = "center" }, {
			ui.text("Luau panel", { size = 15, weight = "semibold" }),
			ui.spacer(),
			ui.text(`{#items} rows · selected {selected} · {state.presses} presses`, { size = 12, color = "text-secondary" }),
		}),
		ui.row({ w = "full", gap = 6, align = "center" }, {
			button("shuffle", "Shuffle", function()
				state.shuffles += 1
				rows.shuffle(items, state.shuffles)
				changed(true)
			end),
			button("pulse", "Pulse", pulse),
			button("ping", "Ping", function()
				pinged:Fire(state.pings + 1)
			end),
			button("tab-toggle", if state.tab == "list" then "Props" else "List", function()
				state.tab = if state.tab == "list" then "props" else "list"
				changed(false)
			end),
			ui.spacer(),
			ui.box({ w = 120, h = 6, radius = 3, fill = "separator", role = "progressbar", label = "Pulse progress" }, {
				ui.box({ w = `{state.pulse * 10}%`, h = "100%", radius = 3, fill = ui.hex("#009fff") }),
			}),
			ui.text(`{state.pings} pings`, { size = 12, color = "text-secondary", w = 60 }),
		}),
	})
end

local function render(view)
	local body
	if state.tab == "props" then
		body = showcase.render(
			state.pill,
			state.cardSlot,
			view.reducedMotion,
			state.scrollY,
			state.scrollMaxY,
			state.scrollFy,
			function(i: number)
				state.pill = i
				changed(false)
			end,
			function()
				state.cardSlot = 1 - state.cardSlot
				changed(false)
			end,
			function(e)
				state.scrollY = e.y
				state.scrollMaxY = e.maxY
				state.scrollFy = e.fy
			end
		)
	else
		body = ui.virtualList({
			key = "items",
			w = "full",
			grow = 1,
			count = #items,
			estimatedRowHeight = 28,
			version = listVersion,
			renderRow = function(i: number)
				return rows.row(items[i], i == state.selected, function()
					select(i)
				end)
			end,
		})
	end
	return ui.col({ key = "panel", w = "full", h = "full", fill = "bg" }, {
		view:Memo("header", headerVersion, header),
		ui.box({ w = "full", h = 1, fill = "separator" }),
		body,
	})
end

return {
	render = render,
	select = select,
	setTab = function(tab: string)
		state.tab = tab
		changed(false)
	end,
	selected = function()
		return state.selected
	end,
	panel20 = function(view)
		return rows.panel20(state.presses)
	end,
	saveHotState = function()
		return state
	end,
	loadHotState = function(saved)
		for k, v in saved do
			state[k] = v
		end
		rows.shuffle(items, state.shuffles)
	end,
}
"""#

    private static let showcaseLuauSource = #"""
--!strict
-- Showcase of rune-luau layout, transform, outline, clip, line-clamp, matched-flight, and ARIA props.
local ui = require("@rune/ui")

local CARD = table.freeze({
	pad = 12,
	gap = 8,
	radius = 8,
	fill = "card",
	border = "card-border",
	borderWidth = 1,
})

local SAMPLE_TEXT = "Shared-element flights, line clamping, equal-column grids, percentage sizes, rounded clips, outlines, and 2D transforms all map directly onto Rune El builders from Luau without a custom host node."

local PILLS = { "Alpha", "Bravo", "Charlie" }

local function render(
	activePill: number,
	cardSlot: number,
	reducedMotion: boolean,
	scrollY: number,
	scrollMaxY: number,
	scrollFy: number,
	onPill: (number) -> (),
	onSwap: () -> (),
	onScroll: (any) -> ()
)
	local tabChildren = table.create(#PILLS)
	for i, label in PILLS do
		local selected = i == activePill
		tabChildren[i] = ui.row({
			key = `pill-{i}`,
			role = "tab",
			label = label,
			px = 12,
			py = 6,
			radius = 6,
			pressScale = 0.96,
			onPress = function()
				onPill(i)
			end,
		}, {
			selected and ui.box({
				key = "active-pill",
				matched = "showcase-pill",
				matchedCrop = true,
				pin = { left = 0, top = 0, right = 0, bottom = 0 },
				radius = 6,
				fill = ui.hex("#009fff"),
			}),
			ui.text(label, {
				size = 12,
				weight = "medium",
				color = if selected then ui.hex("#ffffff") else "text",
			}),
		})
	end

	local flying = ui.box({
		key = "flying-card",
		matched = "showcase-card",
		w = "100%",
		h = 36,
		radius = 6,
		fill = ui.hex("#009fff"),
		center = true,
		pressScale = 0.95,
		onPress = onSwap,
	}, { ui.text("Click to fly", { size = 12, weight = "semibold", color = ui.hex("#ffffff") }) })

	return ui.col({ key = "showcase", w = "full", grow = 1, pad = 16, gap = 14, scrollY = true }, {
		-- 1. Equal-column grid (`cols = 3`) with maxLines, transforms/outline, and clip/aspect/raise
		ui.box({ key = "props-grid", w = "full", cols = 3, gap = 12 }, {
			ui.col(CARD, { key = "card-clamp" }, {
				ui.text("maxLines = 2", { size = 12, weight = "semibold" }),
				ui.text(SAMPLE_TEXT, { key = "clamped-copy", size = 12, color = "text-secondary", maxLines = 2 }),
				ui.text("maxLines = 0 shows every line", { size = 11, color = "text-secondary", maxLines = 0 }),
			}),
			ui.col(CARD, { key = "card-transform", outline = ui.hex("#009fff"), outlineWidth = 2 }, {
				ui.text("rotate / scale / outline", { size = 12, weight = "semibold" }),
				ui.row({ w = "full", h = 68, center = true }, {
					ui.box({
						key = "tilted-tile",
						w = 96,
						h = 42,
						radius = 6,
						fill = "control-off",
						outline = ui.hex("#009fff"),
						outlineWidth = 1.5,
						rotate = -6,
						scale = 0.94,
						origin = { x = 0.5, y = 0.5 },
						offset = { x = 4, y = -2 },
						pressScale = 0.95,
						center = true,
						onPress = onSwap,
					}, { ui.text("-6 deg", { size = 11, mono = true }) }),
				}),
			}),
			ui.col(CARD, { key = "card-clip" }, {
				ui.text("clip = 14 / aspect / raise", { size = 12, weight = "semibold" }),
				ui.row({ w = "full", gap = 8, align = "center" }, {
					ui.box({ key = "clipped-box", w = 88, aspect = 1.6, clip = 14, fill = "control-off" }, {
						ui.box({ w = 120, h = 24, fill = ui.hex("#009fff") }),
					}),
					ui.box({
						key = "raised-badge",
						px = 8,
						py = 4,
						radius = 4,
						fill = ui.hex("#009fff"),
						raise = true,
						offset = { x = -18, y = -8 },
						role = "tooltip",
						label = "Raised badge",
					}, { ui.text("raise", { size = 11, color = ui.hex("#ffffff") }) }),
				}),
			}),
		}),

		-- 2. Shared-element flight (`matched` + `matchedCrop`) and `role = "tablist"`
		ui.col(CARD, { key = "card-matched", w = "full" }, {
			ui.row({ w = "full", align = "center", justify = "between" }, {
				ui.text("matched + matchedCrop", { size = 12, weight = "semibold" }),
				ui.row({ key = "demo-tablist", role = "tablist", label = "Showcase tabs", gap = 4, pad = 3, radius = 8, fill = "control-off" }, tabChildren),
			}),
			ui.box({ w = "full", cols = 2, gap = 12 }, {
				ui.box({ key = "slot-0", h = 44, pad = 4, radius = 8, fill = "bg" }, { cardSlot == 0 and flying }),
				ui.box({ key = "slot-1", h = 44, pad = 4, radius = 8, fill = "bg" }, { cardSlot == 1 and flying }),
			}),
		}),

		-- 3. Percentage sizing (`w = "40%"`, `h = "60%"`) and ARIA roles
		ui.col(CARD, { key = "card-percent", w = "full" }, {
			ui.text("Percentage sizes (40% / 75% width, 60% height) & ARIA roles", { size = 12, weight = "semibold" }),
			ui.box({ key = "pct-track", w = "full", h = 40, pad = 4, radius = 6, fill = "bg", role = "progressbar", label = "40 percent bar" }, {
				ui.box({ key = "pct-fill", w = "40%", h = "60%", radius = 4, fill = ui.hex("#009fff") }),
			}),
			ui.row({ w = "full", gap = 8 }, {
				ui.box({ key = "role-slider", role = "slider", label = "Gain", w = "75%", h = 10, radius = 5, fill = "control-off" }),
				ui.text("75%", { size = 11, mono = true, color = "text-secondary" }),
			}),
		}),

		-- 4. Coalesced `onScroll` indicator and `view.reducedMotion` readout
		ui.col(CARD, { key = "card-scroll-motion", w = "full" }, {
			ui.row({ w = "full", align = "center", justify = "between", gap = 8 }, {
				ui.text("onScroll & view.reducedMotion", { size = 12, weight = "semibold" }),
				ui.row({ gap = 8, align = "center" }, {
					ui.box({
						key = "reduced-motion-readout",
						role = "status",
						label = if reducedMotion then "reducedMotion on" else "reducedMotion off",
						px = 8,
						py = 2,
						radius = 4,
						fill = "control-off",
					}, {
						ui.text(if reducedMotion then "reducedMotion: on" else "reducedMotion: off", { size = 11, mono = true }),
					}),
					ui.text(
						`{math.round(scrollY)} / {math.round(scrollMaxY)} · {math.round(scrollFy * 100)}%`,
						{ key = "scroll-readout", role = "status", size = 11, mono = true, tabular = true, color = "text-secondary" }
					),
				}),
			}),
			ui.box({ key = "scroll-progress", w = "full", h = 6, radius = 3, fill = "bg", role = "progressbar", label = "Scroll progress" }, {
				ui.box({ w = `{math.round(scrollFy * 100)}%`, h = "100%", radius = 3, fill = ui.hex("#009fff") }),
			}),
			ui.col({
				key = "scroll-demo",
				label = "Scrollable demo list",
				w = "full",
				h = 96,
				pad = 6,
				gap = 4,
				radius = 6,
				fill = "bg",
				scrollY = true,
				onScroll = onScroll,
			}, {
				ui.text("Scroll line 1 — coalesced onScroll delivers x, y, maxX, maxY, fy", { size = 11, color = "text-secondary" }),
				ui.text("Scroll line 2 — unchanged re-renders never re-fire", { size = 11, color = "text-secondary" }),
				ui.text("Scroll line 3 — multiple moves before poll keep newest offset", { size = 11, color = "text-secondary" }),
				ui.text("Scroll line 4 — fy clamps to [0, 1] and is 0 when maxY == 0", { size = 11, color = "text-secondary" }),
				ui.text("Scroll line 5 — watch the progress bar and readout above", { size = 11, color = "text-secondary" }),
				ui.text("Scroll line 6 — works on ui.col, ui.row, ui.box, and ui.virtualList", { size = 11, color = "text-secondary" }),
				ui.text("Scroll line 7 — view.reducedMotion follows system or cx override", { size = 11, color = "text-secondary" }),
				ui.text("Scroll line 8 — bottom of scrollable demo list", { size = 11, color = "text-secondary" }),
			}),
		}),
	})
end

return {
	render = render,
}
"""#
}

public func luauPanelView(_ s: LuauPanelState, _ cx: inout Cx<LuauPanelState>) -> El<LuauPanelState> {
    s.script.setWaker(cx.waker)
    let panel = s.surfaceName == "render"
        ? s.script.view(cx)
        : s.script.surface(cx, name: s.surfaceName)
    return col()
        .sizeFull()
        .child(panel)
}

@main
public enum RuneLuauPanelApp {
    public static func makeSpec() -> AppSpec<LuauPanelState> {
        AppSpec<LuauPanelState>(
            title: "Luau panel",
            size: Vec2(720, 640),
            dark: true,
            state: LuauPanelState.initial(),
            poll: { state, now, tx in
                state.script.poll(now: now, tx: &tx)
            },
            view: luauPanelView
        )
        .scene("panel") { $0.surfaceName = "render" }
        .scene("panel20") { $0.surfaceName = "panel20" }
        .scene("props") { state in
            state.surfaceName = "render"
            _ = try? state.script.query("setTab", args: [.string("props")])
        }
    }

    public static func main() throws {
        try RuneApp.run(makeSpec())
    }
}
