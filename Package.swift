// swift-tools-version: 6.4

import PackageDescription

// Swift 6.4 ships Clang 21, which can build Rune's Windows C++ shims
// despite the MSVC 14.52 STL's Clang 22 version check.
#if os(Windows) && compiler(>=6.4) && !compiler(>=6.5)
let windowsCxxSettings: [CXXSetting] = [
    .define("_ALLOW_COMPILER_AND_STL_VERSION_MISMATCH", .when(platforms: [.windows])),
]
#else
let windowsCxxSettings: [CXXSetting] = []
#endif

let package = Package(
    name: "swift-rune",
    platforms: [
        .macOS(.v14),
        .iOS(.v17),
        .tvOS(.v17),
        .visionOS(.v1),
    ],
    products: [
        .library(name: "RuneCore", targets: ["RuneCore"]),
        .library(name: "RuneEdit", targets: ["RuneEdit"]),
        .library(name: "RuneText", targets: ["RuneText"]),
        .library(name: "RuneSpell", targets: ["RuneSpell"]),
        .library(name: "RuneImage", targets: ["RuneImage"]),
        .library(name: "RuneMedia", targets: ["RuneMedia"]),
        .library(name: "RuneRender", targets: ["RuneRender"]),
        .library(name: "RunePaint", targets: ["RunePaint"]),
        .library(name: "RuneGPU", targets: ["RuneGPU"]),
        .library(name: "RunePresent", targets: ["RunePresent"]),
        .library(name: "RuneTransfer", targets: ["RuneTransfer"]),
        .library(name: "RuneEmbed", targets: ["RuneEmbed"]),
        .library(name: "RuneKitCore", targets: ["RuneKitCore"]),
        .library(name: "RuneHeadless", targets: ["RuneHeadless"]),
        .library(name: "RunePreview", targets: ["RunePreview"]),
        .library(name: "RunePsychoScript", targets: ["RunePsychoScript"]),
        .library(name: "RuneJustify", targets: ["RuneJustify"]),
        .library(name: "RuneMotion", targets: ["RuneMotion"]),
        .library(name: "RuneRef", targets: ["RuneRef"]),
        .library(name: "RuneI18n", targets: ["RuneI18n"]),
        .library(name: "Rune", targets: ["Rune"]),
        .library(name: "RuneKit", targets: ["RuneKit"]),
        .library(name: "RuneNotify", targets: ["RuneNotify"]),
        .library(name: "RuneSpeech", targets: ["RuneSpeech"]),
        .library(name: "RuneMac", targets: ["RuneMac"]),
        .library(name: "RunePerf", targets: ["RunePerf"]),
        .library(name: "RunePerfMonitor", targets: ["RunePerfMonitor"]),
        .library(name: "RuneHighlights", targets: ["RuneHighlights"]),
        .library(name: "RuneFX", targets: ["RuneFX"]),
        .library(name: "RuneLight", targets: ["RuneLight"]),
        .library(name: "RuneKnobs", targets: ["RuneKnobs"]),
        .library(name: "RuneMermaid", targets: ["RuneMermaid"]),
        .library(name: "OpenCodeTheme", targets: ["OpenCodeTheme"]),
        .library(name: "RuneTaffy", targets: ["RuneTaffy"]),
        .library(name: "RuneLuau", targets: ["RuneLuau"]),
        .library(name: "RuneRegister", targets: ["RuneRegister"]),
        .library(name: "RuneStaging", targets: ["RuneStaging"]),
        .library(name: "RuneHot", targets: ["RuneHot"]),
        .library(
            name: "RuneDynamicRuntime",
            type: .dynamic,
            targets: [
                "RuneEmbed",
                "RunePreview",
                "RunePsychoScript",
                "Rune", "RuneKit", "RuneMotion", "RuneRef", "RuneI18n",
                "RuneHighlights", "RuneMermaid", "RuneTaffy", "RuneJustify", "OpenCodeTheme",
                "RuneFX", "RuneLight", "RuneKnobs", "RuneLuau", "RunePerf", "RunePerfMonitor",
                "RuneNotify", "RuneMac", "RuneRegister", "RuneStaging", "RuneHot",
            ]
        ),
        .library(name: "RuneHelloAndroid", type: .dynamic, targets: ["RuneHelloAndroid"]),
        .library(name: "RuneIOSHello", targets: ["RuneIOSHello"]),
        .library(name: "RuneAndroidHello", type: .dynamic, targets: ["RuneAndroidHello"]),
        .library(name: "RuneAndroidGallery", type: .dynamic, targets: ["RuneAndroidGallery"]),
        .executable(name: "rune-embed-host", targets: ["RuneEmbedHost"]),
        .executable(name: "rune-capture-viewer", targets: ["RuneCaptureViewer"]),
        .executable(name: "rune", targets: ["RuneCLI"]),
        .executable(name: "rune-dev-guard", targets: ["RuneCLI"]),
        .executable(name: "rune-psychoscript-panel", targets: ["RunePsychoScriptPanel"]),
        .executable(name: "rune-psychoscript-bench", targets: ["RunePsychoScriptBench"]),
        .executable(name: "rune-react-port", targets: ["RuneReactPort"]),
        .executable(name: "rune-electron-port", targets: ["RuneElectronPort"]),
        .executable(name: "rune-perf-panel", targets: ["RunePerfPanel"]),
        .executable(name: "rune-hot", targets: ["RuneHotCLI"]),
        .executable(name: "rune-hello", targets: ["RuneHello"]),
        .executable(name: "rune-todo", targets: ["RuneTodo"]),
        .executable(name: "rune-settings", targets: ["RuneSettings"]),
        .executable(name: "rune-ref", targets: ["RuneRefCLI"]),
        .executable(name: "rune-parity", targets: ["RuneParityCLI"]),
        .executable(name: "rune-shapes", targets: ["RuneShapes"]),
        .executable(name: "rune-glass-card", targets: ["RuneGlassCard"]),
        .executable(name: "rune-launcher", targets: ["RuneLauncher"]),
        .executable(name: "rune-playground", targets: ["RunePlayground"]),
        .executable(name: "rune-kit-gallery", targets: ["RuneKitGallery"]),
        .executable(name: "rune-motion-bento", targets: ["RuneMotionBento"]),
        .executable(name: "rune-background", targets: ["RuneBackground"]),
        .executable(name: "rune-cursed-settings", targets: ["RuneCursedSettings"]),
        .executable(name: "rune-drag-out", targets: ["RuneDragOut"]),
        .executable(name: "rune-drop-files", targets: ["RuneDropFiles"]),
        .executable(name: "rune-frosted-bar", targets: ["RuneFrostedBar"]),
        .executable(name: "rune-glass-panel", targets: ["RuneGlassPanel"]),
        .executable(name: "rune-knobs", targets: ["RuneKnobsDemo"]),
        .executable(name: "rune-lab", targets: ["RuneLab"]),
        .executable(name: "rune-live-values", targets: ["RuneLiveValues"]),
        .executable(name: "rune-luau-panel", targets: ["RuneLuauPanel"]),
        .executable(name: "rune-matched", targets: ["RuneMatched"]),
        .executable(name: "rune-odometer", targets: ["RuneOdometer"]),
        .executable(name: "rune-overlay", targets: ["RuneOverlay"]),
        .executable(name: "rune-overlay-lab", targets: ["RuneOverlayLab"]),
        .executable(name: "rune-rich-clipboard", targets: ["RuneRichClipboard"]),
        .executable(name: "rune-showreel", targets: ["RuneShowreel"]),
        .executable(name: "rune-site-scenes", targets: ["RuneSiteScenes"]),
        .executable(name: "rune-sketch", targets: ["RuneSketch"]),
        .executable(name: "rune-video-player", targets: ["RuneVideoPlayer"]),
        .executable(name: "rune-video-tiles", targets: ["RuneVideoTiles"]),
        .executable(name: "rune-web-hello", targets: ["RuneWebHello"]),
        .executable(name: "rune-web-showcase", targets: ["RuneWebShowcase"]),
        .executable(name: "rune-ref-hashes", targets: ["RuneRefHashes"]),
        .executable(name: "rune-kit-glyphs", targets: ["RuneKitGlyphs"]),
        .executable(name: "rune-kit-scroll-x", targets: ["RuneKitScrollX"]),
        .executable(name: "rune-kit-tree", targets: ["RuneKitTree"]),
        .executable(name: "rune-scroll-keys", targets: ["RuneScrollKeys"]),
        .executable(name: "rune-text-glide", targets: ["RuneTextGlide"]),
        .executable(name: "rune-text-coverage", targets: ["RuneTextCoverage"]),
        .executable(name: "rune-slow-click", targets: ["RuneSlowClick"]),
        .executable(name: "rune-kit-shortcut-recorder", targets: ["RuneKitShortcutRecorder"]),
        .executable(name: "rune-sticky", targets: ["RuneSticky"]),
        .executable(name: "rune-expressive-press", targets: ["RuneExpressivePress"]),
        .executable(name: "rune-motion-curves", targets: ["RuneMotionCurves"]),
        .executable(name: "rune-fx-first-glow", targets: ["RuneFxFirstGlow"]),
        .executable(name: "rune-fx-gallery", targets: ["RuneFxGallery"]),
        .executable(name: "rune-light-shader-first-use", targets: ["RuneLightShaderFirstUse"]),
        .executable(name: "rune-light-frame-bench", targets: ["RuneLightFrameBench"]),
        .executable(name: "rune-light-demos", targets: ["RuneLightDemos"]),
        .executable(name: "rune-light-live", targets: ["RuneLightLive"]),
        .executable(name: "rune-light-reel", targets: ["RuneLightReel"]),
        .executable(name: "rune-kit-diff", targets: ["RuneKitDiff"]),
        .executable(name: "rune-one-snap", targets: ["RuneOneSnap"]),
        .executable(name: "rune-custom-titlebar", targets: ["RuneCustomTitlebar"]),
        .executable(name: "rune-keep-stuck", targets: ["RuneKeepStuck"]),
        .executable(name: "rune-scroll-anchor", targets: ["RuneScrollAnchor"]),
        .executable(name: "rune-growth-reorder", targets: ["RuneGrowthReorder"]),
        .executable(name: "rune-window-resize", targets: ["RuneWindowResize"]),
        .executable(name: "rune-canvas-input", targets: ["RuneCanvasInput"]),
        .executable(name: "rune-popup-menu", targets: ["RunePopupMenu"]),
        .executable(name: "rune-motion-bench", targets: ["RuneMotionBench"]),
        .executable(name: "rune-interaction-cost", targets: ["RuneInteractionCost"]),
        .executable(name: "rune-rewind-cost", targets: ["RuneRewindCost"]),
        .executable(name: "rune-luau-bench", targets: ["RuneLuauBench"]),
        .executable(name: "rune-cache-pan-zoom", targets: ["RuneCachePanZoom"]),
        .executable(name: "rune-upload-bench", targets: ["RuneUploadBench"]),
        .executable(name: "rune-metal-dispatch", targets: ["RuneMetalDispatch"]),
        .executable(name: "rune-taffy-adapter-bench", targets: ["RuneTaffyAdapterBench"]),
        .executable(name: "rune-gpu-springs", targets: ["RuneGpuSprings"]),
        .executable(name: "rune-zoom-sweep", targets: ["RuneZoomSweep"]),
        .executable(name: "rune-text-gpu", targets: ["RuneTextGpu"]),
        .executable(name: "rune-text-quality", targets: ["RuneTextQuality"]),
        .executable(name: "rune-tree-swap", targets: ["RuneTreeSwap"]),
        .executable(name: "rune-long-note", targets: ["RuneLongNote"]),
        .executable(name: "rune-scroll-commits", targets: ["RuneScrollCommits"]),
        .executable(name: "rune-kit-layout-text-cost", targets: ["RuneKitLayoutTextCost"]),
        .executable(name: "rune-kit-markdown-resize", targets: ["RuneKitMarkdownResize"]),
        .executable(name: "rune-kit-scroll-bench", targets: ["RuneKitScrollBench"]),
        .executable(name: "rune-embed-cost", targets: ["RuneEmbedCost"]),
        .executable(name: "rune-window-scroll-cost", targets: ["RuneWindowScrollCost"]),
        .executable(name: "rune-overlay-hud-cost", targets: ["RuneOverlayHudCost"]),
        .executable(name: "rune-pacing", targets: ["RunePacing"]),
        .executable(name: "rune-pacing-overlay", targets: ["RunePacingOverlay"]),
        .executable(name: "rune-material-check", targets: ["RuneMaterialCheck"]),
        .executable(name: "rune-live-resize-check", targets: ["RuneLiveResizeCheck"]),
        .executable(name: "rune-spaces-probe", targets: ["RuneSpacesProbe"]),
        .executable(name: "rune-window-panel", targets: ["RuneWindowPanel"]),
        .executable(name: "rune-menu-probe", targets: ["RuneMenuProbe"]),
        .executable(name: "rune-dock-menu-probe", targets: ["RuneDockMenuProbe"]),
        .executable(name: "rune-shortcut-probe", targets: ["RuneShortcutProbe"]),
        .executable(name: "rune-pinch-bench", targets: ["RunePinchBench"]),
        .executable(name: "rune-coretext-compare", targets: ["RuneCoretextCompare"]),
        .executable(name: "rune-occluded-timer", targets: ["RuneOccludedTimer"]),
        .executable(name: "rune-layer-filter-overlay", targets: ["RuneLayerFilterOverlay"]),
        .executable(name: "rune-kit-table", targets: ["RuneKitTable"]),
        .executable(name: "rune-kit-tab-strip", targets: ["RuneKitTabStrip"]),
        .executable(name: "rune-kit-shell", targets: ["RuneKitShell"]),
        .executable(name: "rune-kit-rich-editor", targets: ["RuneKitRichEditor"]),
        .executable(name: "rune-www", targets: ["RuneWww"]),
        .executable(name: "rune-streaming-commit-bench", targets: ["RuneStreamingCommitBench"]),
        .executable(name: "rune-popup-host", targets: ["RunePopupHost"]),
        .executable(name: "rune-menu-repeat-profile", targets: ["RuneMenuRepeatProfile"]),
        .executable(name: "rune-embed-window", targets: ["RuneEmbedWindow"]),
        .executable(name: "rune-independent-present", targets: ["RuneIndependentPresent"]),
        .executable(name: "rune-gradient-triangle-parity", targets: ["RuneGradientTriangleParity"]),
        .executable(name: "rune-cpu-vs-software-gpu-bench", targets: ["RuneCpuVsSoftwareGpuBench"]),
        .executable(name: "rune-effect-damage-cost", targets: ["RuneEffectDamageCost"]),
        .executable(name: "rune-effect-warm-bench", targets: ["RuneEffectWarmBench"]),
        .executable(name: "rune-hold-layout", targets: ["RuneHoldLayout"]),
        .executable(name: "rune-matched-zoom", targets: ["RuneMatchedZoom"]),
        .executable(name: "rune-one-snap-proof", targets: ["RuneOneSnapProof"]),
        .executable(name: "rune-virtual-items-bench", targets: ["RuneVirtualItemsBench"]),
        .executable(name: "rune-fetch", targets: ["RuneFetch"]),
        .executable(name: "rune-hello-floor", targets: ["RuneHelloFloor"]),
        .executable(name: "rune-hello-floor-bare", targets: ["RuneHelloFloorBare"]),
        .executable(name: "rune-launch-floor", targets: ["RuneLaunchFloor"]),
        .executable(name: "rune-kit-markdown-large-bench", targets: ["RuneKitMarkdownLargeBench"]),
        .executable(name: "rune-kit-markdown-math", targets: ["RuneKitMarkdownMath"]),
        .executable(name: "rune-kit-mermaid-snap", targets: ["RuneKitMermaidSnap"]),
        .executable(name: "rune-kit-number-field", targets: ["RuneKitNumberField"]),
        .executable(name: "rune-gpu-compute", targets: ["RuneGpuCompute"]),
    ],
    traits: [
        .default(enabledTraits: ["DesktopMedia"]),
        .trait(name: "BaselineTaffy", description: "Use the reference TaffyTree backend for layout comparisons."),
        .trait(name: "DesktopMedia", description: "Play desktop audio and video and record microphone audio on Linux and Windows."),
        .trait(name: "Speech", description: "Expose the RuneSpeech text-to-speech queue from Rune."),
        .trait(name: "OggAudio", description: "Decode Ogg Opus, Vorbis and Matroska audio on macOS with FFmpeg."),
        .trait(name: "HeifImages", description: "Decode HEIF and HEIC still images with libheif when available."),
        .trait(name: "RunePsychoScriptRuntimeOnly",
               description: "Load precompiled PsychoScript modules without the source transformer or file watcher."),
        .trait(name: "ExrImages", description: "Decode OpenEXR still images."),
        .trait(name: "OpenCodeSlimWebIcons", description: "Embed only core OpenCode provider and file icons. Load extended icon packs at runtime."),
        // CoreOnly is opt-in so existing RuneKit clients retain every widget, including
        // builds using --disable-default-traits to omit native media dependencies.
        .trait(name: "RuneKitCoreOnly", description: "Build the base RuneKit controls and selected studio widgets."),
        .trait(name: "RuneKitAnsiLog", description: "Include ANSI log views in a core-only RuneKit build."),
        .trait(name: "RuneKitChart", description: "Include charts in a core-only RuneKit build."),
        .trait(name: "RuneKitCodeEditor", description: "Include the code editor and read-only code views."),
        .trait(
            name: "RuneKitMediaViewer", description: "Include media viewer controls.",
            enabledTraits: ["RuneKitTimeline", "RuneKitZoomPan"]
        ),
        .trait(name: "RuneKitNodeGraph", description: "Include node graph controls.", enabledTraits: ["RuneKitZoomPan"]),
        .trait(name: "RuneKitNumberPad", description: "Include numeric, date and time keypads."),
        .trait(name: "RuneKitSortable", description: "Include styled sortable lists."),
        .trait(name: "RuneKitSwipeRow", description: "Include styled swipe rows."),
        .trait(name: "RuneKitTimeline", description: "Include timeline controls.", enabledTraits: ["RuneKitZoomPan"]),
        .trait(name: "RuneKitWheelPicker", description: "Include wheel pickers for options, dates and times."),
        .trait(name: "RuneKitZoomPan", description: "Include the zoomable Canvas control."),
        .trait(
            name: "RuneKitStudio", description: "Include all RuneKit studio widgets.",
            enabledTraits: [
                "RuneKitAnsiLog", "RuneKitChart", "RuneKitCodeEditor", "RuneKitMediaViewer",
                "RuneKitNodeGraph", "RuneKitNumberPad", "RuneKitSortable", "RuneKitSwipeRow",
                "RuneKitTimeline", "RuneKitWheelPicker", "RuneKitZoomPan",
            ]
        )
    ],
    targets: [
        .systemLibrary(name: "CWebP", pkgConfig: "libwebpdemux", providers: [
            .apt(["libwebp-dev"]), .yum(["libwebp-devel"])
        ]),
        .target(name: "CRuneDesktopImages", dependencies: [
            .target(name: "CGtk3", condition: .when(platforms: [.linux])),
            .target(name: "CWebP", condition: .when(platforms: [.linux])),
        ], linkerSettings: [
            .linkedFramework("AppKit", .when(platforms: [.macOS])),
            .linkedLibrary("gdk_pixbuf-2.0", .when(platforms: [.linux])),
            .linkedLibrary("gobject-2.0", .when(platforms: [.linux])),
            .linkedLibrary("glib-2.0", .when(platforms: [.linux])),
            .linkedLibrary("png", .when(platforms: [.linux])),
            .linkedLibrary("jpeg", .when(platforms: [.linux])),
            .linkedLibrary("webpdemux", .when(platforms: [.linux])),
            .linkedLibrary("lcms2", .when(platforms: [.linux])),
            .linkedLibrary("windowscodecs", .when(platforms: [.windows])),
            .linkedLibrary("jnigraphics", .when(platforms: [.android])),
            .linkedLibrary("dl", .when(platforms: [.android, .linux])),
            .linkedLibrary("ole32", .when(platforms: [.windows])),
        ]),
        .systemLibrary(name: "CGStreamer", pkgConfig: "gstreamer-app-1.0", providers: [
            .apt(["libgstreamer-plugins-base1.0-dev"]), .yum(["gstreamer1-plugins-base-devel"])
        ]),
        .systemLibrary(name: "CFFmpeg", pkgConfig: "libavformat", providers: [
            .brew(["ffmpeg"]),
            .apt(["libavformat-dev", "libavcodec-dev", "libavutil-dev", "libswresample-dev"]),
        ]),
        .target(name: "CRuneForeignAudio", dependencies: ["CFFmpeg"], linkerSettings: [
            .linkedLibrary("avformat"), .linkedLibrary("avcodec"),
            .linkedLibrary("avutil"), .linkedLibrary("swresample"),
        ]),
        .target(name: "CRuneVoice"),
        .target(name: "CRuneMedia", dependencies: [
            .target(name: "CGStreamer", condition: .when(platforms: [.linux]))
        ], cxxSettings: windowsCxxSettings, linkerSettings: [
            .linkedLibrary("runtimeobject", .when(platforms: [.windows])),
            .linkedLibrary("gstvideo-1.0", .when(platforms: [.linux])),
            .linkedLibrary("mfplat", .when(platforms: [.windows])),
            .linkedLibrary("mfreadwrite", .when(platforms: [.windows])),
            .linkedLibrary("mfuuid", .when(platforms: [.windows])),
            .linkedLibrary("mfplay", .when(platforms: [.windows])),
            .linkedLibrary("ole32", .when(platforms: [.windows])),
        ]),
        .systemLibrary(name: "CSDL2", pkgConfig: "sdl2", providers: [
            .apt(["libsdl2-dev"]), .yum(["SDL2-devel"])
        ]),
        .systemLibrary(name: "CPangoCairo", pkgConfig: "pangocairo", providers: [
            .apt(["libpango1.0-dev"]), .yum(["pango-devel"])
        ]),
        .systemLibrary(name: "CATKBridge", pkgConfig: "atk-bridge-2.0", providers: [
            .apt(["libatk-bridge2.0-dev"]), .yum(["at-spi2-core-devel"])
        ]),
        .systemLibrary(name: "CGtk3", pkgConfig: "gtk+-3.0", providers: [
            .apt(["libgtk-3-dev"]), .yum(["gtk3-devel"])
        ]),
        .target(name: "CRuneGL", linkerSettings: [
            .linkedLibrary("EGL", .when(platforms: [.linux, .android])),
            .linkedLibrary("dl", .when(platforms: [.linux, .android])),
            .linkedLibrary("pthread", .when(platforms: [.linux])),
        ]),
        .target(name: "CRuneGPUSelection", linkerSettings: [
            .linkedLibrary("dl", .when(platforms: [.linux])),
            .linkedLibrary("EGL", .when(platforms: [.linux])),
            .linkedLibrary("wayland-client", .when(platforms: [.linux])),
        ]),
        .target(name: "CRuneAndroid", dependencies: [
            .target(name: "CRuneNotify", condition: .when(platforms: [.android])),
        ], linkerSettings: [
            .linkedLibrary("EGL", .when(platforms: [.android])),
            .linkedLibrary("GLESv3", .when(platforms: [.android])),
            .linkedLibrary("android", .when(platforms: [.android])),
            .linkedLibrary("log", .when(platforms: [.android])),
            .linkedLibrary("dl", .when(platforms: [.android])),
        ]),
        .target(name: "CRuneAppKit", linkerSettings: [
            .linkedFramework("AppKit", .when(platforms: [.macOS]))
        ]),
        .target(name: "CRuneWin32", dependencies: [
            .target(name: "CRuneProcwatch", condition: .when(platforms: [.windows]))
        ], cxxSettings: windowsCxxSettings, linkerSettings: [
            .linkedLibrary("user32", .when(platforms: [.windows])),
            .linkedLibrary("gdi32", .when(platforms: [.windows])),
            .linkedLibrary("dwmapi", .when(platforms: [.windows])),
            .linkedLibrary("shell32", .when(platforms: [.windows])),
            .linkedLibrary("shlwapi", .when(platforms: [.windows])),
            .linkedLibrary("opengl32", .when(platforms: [.windows])),
            .linkedLibrary("imm32", .when(platforms: [.windows])),
            .linkedLibrary("comctl32", .when(platforms: [.windows])),
            .linkedLibrary("uiautomationcore", .when(platforms: [.windows])),
            .linkedLibrary("oleaut32", .when(platforms: [.windows])),
            .linkedLibrary("ole32", .when(platforms: [.windows])),
            .linkedLibrary("uuid", .when(platforms: [.windows])),
            .linkedLibrary("advapi32", .when(platforms: [.windows])),
        ]),
        .target(name: "CRuneLinux", dependencies: [
            .target(name: "CRuneGPUSelection", condition: .when(platforms: [.linux])),
            "CRuneNotify",
            .target(name: "CSDL2", condition: .when(platforms: [.linux])),
            .target(name: "CGtk3", condition: .when(platforms: [.linux])),
        ], linkerSettings: [
            .linkedLibrary("X11", .when(platforms: [.linux])),
            .linkedLibrary("Xi", .when(platforms: [.linux])),
            .linkedLibrary("EGL", .when(platforms: [.linux])),
            .linkedLibrary("X11-xcb", .when(platforms: [.linux])),
            .linkedLibrary("xcb", .when(platforms: [.linux])),
            .linkedLibrary("xcb-shm", .when(platforms: [.linux])),
            .linkedLibrary("Xext", .when(platforms: [.linux])),
            .linkedLibrary("wayland-client", .when(platforms: [.linux])),
            .linkedLibrary("wayland-egl", .when(platforms: [.linux])),
            .linkedLibrary("xkbcommon", .when(platforms: [.linux])),
        ]),
        .target(name: "CRuneLinuxA11y", dependencies: [
            .target(name: "CATKBridge", condition: .when(platforms: [.linux])),
            .target(name: "CPangoCairo", condition: .when(platforms: [.linux]))
        ], linkerSettings: [
            .linkedLibrary("pango-1.0", .when(platforms: [.linux])),
            .linkedLibrary("atk-1.0", .when(platforms: [.linux])),
            .linkedLibrary("atspi", .when(platforms: [.linux])),
            .linkedLibrary("dbus-1", .when(platforms: [.linux])),
            .linkedLibrary("glib-2.0", .when(platforms: [.linux])),
            .linkedLibrary("gobject-2.0", .when(platforms: [.linux])),
        ]),
        .target(name: "CRuneDesktopServices", dependencies: [
            .target(name: "CRuneLinux", condition: .when(platforms: [.linux])),
            .target(name: "CRuneLinuxA11y", condition: .when(platforms: [.linux])),
            .target(name: "CGtk3", condition: .when(platforms: [.linux])),
            .target(name: "CSDL2", condition: .when(platforms: [.linux])),
        ], linkerSettings: [
            .linkedLibrary("X11", .when(platforms: [.linux])),
            .linkedLibrary("xcb", .when(platforms: [.linux])),
            .linkedLibrary("xkbcommon", .when(platforms: [.linux])),
            .linkedLibrary("wayland-client", .when(platforms: [.linux])),
            .linkedLibrary("user32", .when(platforms: [.windows])),
            .linkedLibrary("gdi32", .when(platforms: [.windows])),
            .linkedLibrary("shell32", .when(platforms: [.windows])),
            .linkedLibrary("ole32", .when(platforms: [.windows])),
            .linkedLibrary("uuid", .when(platforms: [.windows])),
            .linkedLibrary("iphlpapi", .when(platforms: [.windows])),
        ]),
        .target(name: "CRuneDesktopText", dependencies: [
            .target(name: "CPangoCairo", condition: .when(platforms: [.linux]))
        ], cxxSettings: windowsCxxSettings, linkerSettings: [
            .linkedLibrary("dwrite", .when(platforms: [.windows])),
            .linkedLibrary("fontconfig", .when(platforms: [.linux])),
            .linkedLibrary("pangoft2-1.0", .when(platforms: [.linux])),
            .linkedLibrary("freetype", .when(platforms: [.linux])),
        ]),
        .target(name: "CRuneOffscreenGL", dependencies: [
            .target(name: "CRuneGPUSelection", condition: .when(platforms: [.linux])),
            "CRuneGL", .target(name: "CRuneWin32", condition: .when(platforms: [.windows]))
        ], linkerSettings: [
            .linkedFramework("OpenGL", .when(platforms: [.macOS])),
            .linkedLibrary("EGL", .when(platforms: [.linux])),
            .linkedLibrary("GLESv2", .when(platforms: [.linux])),
            .linkedLibrary("dl", .when(platforms: [.linux])),
            .linkedLibrary("opengl32", .when(platforms: [.windows])),
        ]),
        .target(name: "RuneCore", dependencies: ["Rune"]),
        .target(name: "RuneEdit", dependencies: ["Rune"]),
        .target(name: "RuneText", dependencies: ["Rune"]),
        .target(name: "RuneSpell", dependencies: ["Rune"]),
        .target(name: "RuneImage", dependencies: ["Rune"]),
        .target(name: "RuneMedia", dependencies: ["Rune"]),
        .target(name: "RunePaint", dependencies: ["Rune"]),
        .target(name: "RuneRender", dependencies: ["Rune", "RunePaint"]),
        .testTarget(name: "RuneRenderTests", dependencies: ["RuneRender", "RunePaint", "RuneGPU"]),
        .target(name: "RuneGPU", dependencies: ["Rune"]),
        .target(name: "RunePresent", dependencies: ["Rune"]),
        .target(name: "RuneTransfer", dependencies: ["Rune"]),
        .target(name: "RuneEmbed", dependencies: ["Rune"]),
        .target(name: "RuneKitCore", dependencies: ["RuneKit"]),
        .target(name: "RuneHeadless", dependencies: ["Rune", "RuneKit"]),
        .target(name: "RunePreview", dependencies: ["RuneRef"]),
        .target(
            name: "CRuneBrotli",
            exclude: ["README.md", "vendor", "Decoder.inc"],
            sources: ["CRuneBrotli.c"],
            cSettings: [.headerSearchPath("vendor/include")]
        ),
        .target(
            name: "CQuickJS",
            exclude: ["README.md", "vendor/LICENSE", "Scripts"],
            cSettings: [
                .define("RUNE_PSBC_ONLY", .when(traits: ["RunePsychoScriptRuntimeOnly"])),
                .define("_GNU_SOURCE"),
                .define("NDEBUG"),
                .define("WIN32_LEAN_AND_MEAN", .when(platforms: [.windows])),
                .define("_WASI_EMULATED_PROCESS_CLOCKS", .when(platforms: [.wasi])),
                .define("_WASI_EMULATED_SIGNAL", .when(platforms: [.wasi])),
            ],
            linkerSettings: [
                .linkedLibrary("m", .when(platforms: [.linux, .android])),
                .linkedLibrary("wasi-emulated-process-clocks", .when(platforms: [.wasi])),
                .linkedLibrary("wasi-emulated-signal", .when(platforms: [.wasi])),
            ]
        ),
        .target(name: "RunePsychoScript", dependencies: ["CQuickJS", "Rune", "RuneRef"]),
        .target(name: "CPanelScripts", path: "Sources/Examples/CPanelScripts",
                sources: ["PanelScripts.c"], publicHeadersPath: "include",
                cSettings: [.define("RUNE_PSBC_ONLY", .when(traits: ["RunePsychoScriptRuntimeOnly"]))]),
        .target(name: "RunePsychoScriptDemo", dependencies: ["CPanelScripts", "RunePsychoScript", "Rune"],
                path: "Sources/Examples/RunePsychoScriptDemo"),
        .target(name: "RuneJustify"),
        .target(
            name: "RuneMotion",
            path: "Sources/RuneMotion"
        ),
        .target(
            name: "RuneRef",
            path: "Sources/RuneRef"
        ),
        .target(
            name: "RuneI18n",
            dependencies: [
                .target(name: "CRuneDesktopText", condition: .when(platforms: [.wasi])),
            ],
            path: "Sources/RuneI18n",
            linkerSettings: [
                .linkedLibrary("advapi32", .when(platforms: [.windows])),
            ]
        ),
        .target(
            name: "Rune",
            dependencies: [
                "RuneI18n",
                "CRuneDesktopText",
                "CRuneBrotli",
                .target(name: "RuneStaging", condition: .when(platforms: [.macOS, .iOS, .tvOS, .visionOS])),
                "RuneMotion",
                "CRuneVoice",
                .target(name: "RuneSpeech", condition: .when(traits: ["Speech"])),
                .target(name: "CRuneForeignAudio", condition: .when(platforms: [.macOS], traits: ["OggAudio"])),
                "RunePreview",
                "RunePerf",
                "RuneRef",
                "RuneTaffy",
                "RuneJustify",
                .target(name: "CRuneGL", condition: .when(platforms: [.linux, .windows, .android, .macOS])),
                .target(name: "CRuneOffscreenGL", condition: .when(platforms: [.macOS, .linux, .windows])),
                .target(name: "CRuneAppKit", condition: .when(platforms: [.macOS])),
                .target(name: "CRuneAndroid", condition: .when(platforms: [.android])),
                .target(name: "CRuneLinux", condition: .when(platforms: [.linux])),
                .target(name: "CRuneLinuxA11y", condition: .when(platforms: [.linux])),
                .target(name: "CRuneDesktopServices", condition: .when(platforms: [.linux, .windows])),
                .target(name: "CRuneDev", condition: .when(platforms: [.windows])),
                .target(name: "CRuneDesktopImages", condition: .when(platforms: [.macOS, .linux, .windows, .android])),
                .target(name: "CRuneMedia", condition: .when(platforms: [.linux, .windows], traits: ["DesktopMedia"])),
                .target(name: "CRuneWin32", condition: .when(platforms: [.windows])),
            ],
            path: "Sources/Rune",
            resources: [
                .copy("Resources/Cursors"),
                .copy("Resources/Metal"),
                .copy("Resources/GL"),
                .copy("Resources/Fonts"),
                .copy("Resources/Web"),
            ],
            linkerSettings: [
                .linkedLibrary("_FoundationICU", .when(platforms: [.linux, .windows, .android, .wasi])),
                .linkedLibrary("user32", .when(platforms: [.windows])),
                .linkedLibrary("gdi32", .when(platforms: [.windows])),
                .linkedLibrary("dwmapi", .when(platforms: [.windows])),
                .linkedLibrary("ole32", .when(platforms: [.windows])),
                .linkedLibrary("shell32", .when(platforms: [.windows])),
                .linkedLibrary("android", .when(platforms: [.android])),
                .linkedLibrary("log", .when(platforms: [.android])),
            ]
        ),
        .target(name: "CRuneMathEmbedded"),
        .target(
            name: "RuneKit",
            dependencies: [
                .target(name: "CRuneMathEmbedded", condition: .when(platforms: [.wasi])),
                "Rune",
                "RuneI18n",
                "RuneHighlights",
                "RuneMermaid",
                "RunePerf",
            ],
            path: "Sources/RuneKit",
            resources: [
                .copy("Resources/Math"),
            ]
        ),
        .target(name: "CRuneBrowserSpeech"),
        .target(name: "CRuneWindowsSpeech", cxxSettings: windowsCxxSettings, linkerSettings: [
            .linkedLibrary("ole32", .when(platforms: [.windows])),
            .linkedLibrary("sapi", .when(platforms: [.windows])),
            .linkedLibrary("user32", .when(platforms: [.windows])),
        ]),
        .target(name: "RuneSpeech", dependencies: [
            .target(name: "CRuneWindowsSpeech", condition: .when(platforms: [.windows])),
            .target(name: "CRuneBrowserSpeech", condition: .when(platforms: [.wasi])),
        ]),
        .target(name: "CRuneNotify", dependencies: [
            .target(name: "CGtk3", condition: .when(platforms: [.linux])),
        ], cxxSettings: windowsCxxSettings, linkerSettings: [
            .linkedLibrary("gio-2.0", .when(platforms: [.linux])),
            .linkedLibrary("gobject-2.0", .when(platforms: [.linux])),
            .linkedLibrary("glib-2.0", .when(platforms: [.linux])),
            .linkedLibrary("advapi32", .when(platforms: [.windows])),
            .linkedLibrary("shell32", .when(platforms: [.windows])),
            .linkedLibrary("user32", .when(platforms: [.windows])),
            .linkedLibrary("ole32", .when(platforms: [.windows])),
            .linkedLibrary("runtimeobject", .when(platforms: [.windows])),
            .linkedLibrary("uuid", .when(platforms: [.windows])),
        ]),
        .target(
            name: "RuneNotify",
            dependencies: ["CRuneNotify"],
            path: "Sources/RuneNotify"
        ),
        .target(
            name: "RuneMac",
            dependencies: ["RuneNotify"],
            path: "Sources/RuneMac"
        ),
        .target(
            name: "RunePerfMonitor",
            dependencies: ["Rune", "RunePerf", "RuneRef"]
        ),
        .target(name: "CRuneProcwatch", publicHeadersPath: "include", linkerSettings: [
            .linkedLibrary("ws2_32", .when(platforms: [.windows])),
        ]),
        .target(name: "CRuneDev", publicHeadersPath: "include", linkerSettings: [
            .linkedLibrary("ws2_32", .when(platforms: [.windows])),
        ]),
        .target(
            name: "RunePerf",
            dependencies: ["CRuneProcwatch"],
            path: "Sources/RunePerf",
            linkerSettings: [
                .linkedLibrary("psapi", .when(platforms: [.windows])),
                .linkedLibrary("ws2_32", .when(platforms: [.windows])),
            ]
        ),
        .target(
            name: "RuneHighlights",
            dependencies: [
                .target(name: "CRuneDesktopText", condition: .when(platforms: [.wasi])),
            ],
            path: "Sources/RuneHighlights"
        ),
        .target(
            name: "RuneFX",
            dependencies: ["RuneMotion", "Rune",
                .target(name: "CRuneGL", condition: .when(platforms: [.macOS, .linux, .windows, .android]))
            ],
            path: "Sources/RuneFX",
            resources: [
                .copy("Resources/GL"),
                .copy("Resources/Metal"),
            ]
        ),
        .target(
            name: "RuneLight",
            dependencies: ["Rune",
                .target(name: "CRuneGL", condition: .when(platforms: [.macOS, .linux, .windows, .android]))
            ],
            path: "Sources/RuneLight",
            resources: [
                .copy("Resources/GL"),
                .copy("Resources/Metal"),
            ]
        ),
        .target(
            name: "RuneKnobs",
            dependencies: ["Rune"],
            path: "Sources/RuneKnobs"
        ),
        .target(
            name: "RuneMermaid",
            dependencies: [
                "Rune", "RunePerf",
                .target(name: "CRuneDesktopText", condition: .when(platforms: [.wasi])),
            ],
            path: "Sources/RuneMermaid"
        ),
        .target(
            name: "OpenCodeTheme",
            dependencies: ["Rune", "RuneKit"],
            path: "Sources/OpenCodeTheme"
        ),
        .target(
            name: "RuneTaffy",
            path: "Sources/RuneTaffy"
        ),
        .target(
            name: "RuneLuau",
            dependencies: ["Rune"],
            path: "Sources/RuneLuau"
        ),
        .target(
            name: "RuneRegister",
            path: "Sources/RuneRegister"
        ),
        .target(
            name: "RuneStaging",
            path: "Sources/RuneStaging"
        ),
        .target(
            name: "RuneHot",
            dependencies: ["Rune", "RuneKit", "RuneRegister", "RuneMac"],
            path: "Sources/RuneHot"
        ),
        .executableTarget(
            name: "RuneHotCLI",
            dependencies: ["Rune", "RuneHot", "RuneRef"],
            path: "Sources/RuneHotCLI"
        ),
        .executableTarget(
            name: "RuneHello",
            dependencies: ["Rune", "RuneHelloScene"],
            path: "Sources/Examples/RuneHello"
        ),
        .target(name: "RuneHelloScene", dependencies: ["Rune"], path: "Sources/Examples/RuneHelloScene"),
        .target(name: "RuneHelloAndroid", dependencies: ["Rune", "RuneHelloScene"], path: "Sources/Examples/RuneHelloAndroid"),
        .executableTarget(
            name: "RuneTodo",
            dependencies: ["Rune"],
            path: "Sources/Examples/RuneTodo"
        ),
        .executableTarget(
            name: "RuneSettings",
            dependencies: ["Rune", "RuneKit", "RuneMotion"],
            path: "Sources/Examples/RuneSettings"
        ),
        .executableTarget(
            name: "RuneRefCLI",
            dependencies: ["RuneRef", "Rune"],
            path: "Sources/Examples/RuneRefCLI"
        ),
        .executableTarget(
            name: "RuneParityCLI",
            dependencies: ["RuneRef", "Rune"],
            path: "Sources/Examples/RuneParityCLI"
        ),
        .executableTarget(
            name: "RuneShapes",
            dependencies: ["Rune"],
            path: "Sources/Examples/RuneShapes"
        ),
        .executableTarget(
            name: "RuneGlassCard",
            dependencies: ["Rune"],
            path: "Sources/Examples/RuneGlassCard"
        ),
        .executableTarget(
            name: "RuneLauncher",
            dependencies: ["Rune"],
            path: "Sources/Examples/RuneLauncher"
        ),
        .executableTarget(
            name: "RunePlayground",
            dependencies: ["Rune", "RuneKit"],
            path: "Sources/Examples/RunePlayground"
        ),
        .target(
            name: "RuneKitGalleryScene",
            dependencies: ["Rune", "RuneKit", "RuneKnobs", "OpenCodeTheme", "RuneRegister"],
            path: "Sources/Examples/RuneKitGalleryScene",
            resources: [.copy("golden/default-look.txt")]
        ),
        .executableTarget(
            name: "RuneKitGallery",
            dependencies: ["Rune", "RuneKit", "OpenCodeTheme", "RuneKitGalleryScene"],
            path: "Sources/Examples/RuneKitGallery"
        ),
        .executableTarget(
            name: "RuneMotionBento",
            dependencies: ["Rune", "RuneMotion", "RuneKit"],
            path: "Sources/Examples/RuneMotionBento"
        ),
        .executableTarget(
            name: "RuneBackground",
            dependencies: ["Rune", "RuneFX", "RuneLight"],
            path: "Sources/Examples/RuneBackground"
        ),
        .target(
            name: "RuneDemoRendering",
            dependencies: ["Rune", "RuneFX", "RuneLight",
                .target(name: "CRuneGL", condition: .when(platforms: [.linux, .windows, .android]))
            ],
            path: "Sources/Examples/RuneDemoRendering"
        ),
        .executableTarget(
            name: "RuneCursedSettings",
            dependencies: ["Rune", "RuneMotion", "RuneKit", "OpenCodeTheme", "RuneFX", "RuneLight", "RuneDemoRendering"],
            path: "Sources/Examples/RuneCursedSettings"
        ),
        .executableTarget(
            name: "RuneDragOut",
            dependencies: ["Rune", "RuneKit"],
            path: "Sources/Examples/RuneDragOut"
        ),
        .executableTarget(
            name: "RuneDropFiles",
            dependencies: ["Rune", "RuneKit"],
            path: "Sources/Examples/RuneDropFiles"
        ),
        .executableTarget(
            name: "RuneFrostedBar",
            dependencies: ["Rune", "RuneKit"],
            path: "Sources/Examples/RuneFrostedBar"
        ),
        .executableTarget(
            name: "RuneGlassPanel",
            dependencies: ["Rune", "RuneLight", "RuneKit"],
            path: "Sources/Examples/RuneGlassPanel"
        ),
        .executableTarget(
            name: "RuneKnobsDemo",
            dependencies: ["Rune", "RuneKnobs", "RuneKit"],
            path: "Sources/Examples/RuneKnobsDemo"
        ),
        .executableTarget(
            name: "RuneLab",
            dependencies: ["Rune", "RuneMotion", "RuneKit", "OpenCodeTheme", "RuneFX", "RuneLight", "RuneDemoRendering"],
            path: "Sources/Examples/RuneLab"
        ),
        .executableTarget(
            name: "RuneLiveValues",
            dependencies: ["Rune", "RuneKit"],
            path: "Sources/Examples/RuneLiveValues"
        ),
        .executableTarget(
            name: "RuneLuauPanel",
            dependencies: ["Rune", "RuneLuau", "RuneKit"],
            path: "Sources/Examples/RuneLuauPanel"
        ),
        .executableTarget(
            name: "RuneMatched",
            dependencies: ["Rune", "RuneMotion", "RuneKit"],
            path: "Sources/Examples/RuneMatched"
        ),
        .executableTarget(
            name: "RuneOdometer",
            dependencies: ["Rune", "RuneMotion", "RuneKit"],
            path: "Sources/Examples/RuneOdometer"
        ),
        .executableTarget(
            name: "RuneOverlay",
            dependencies: ["Rune", "RuneKit"],
            path: "Sources/Examples/RuneOverlay"
        ),
        .executableTarget(
            name: "RuneOverlayLab",
            dependencies: ["Rune", "RuneKit"],
            path: "Sources/Examples/RuneOverlayLab"
        ),
        .executableTarget(
            name: "RuneRichClipboard",
            dependencies: ["Rune", "RuneKit"],
            path: "Sources/Examples/RuneRichClipboard"
        ),
        .executableTarget(
            name: "RuneShowreel",
            dependencies: ["Rune", "RuneMotion", "RuneKit", "OpenCodeTheme", "RuneFX", "RuneLight", "RuneMermaid", "RuneDemoRendering"],
            path: "Sources/Examples/RuneShowreel"
        ),
        .executableTarget(
            name: "RuneSiteScenes",
            dependencies: ["Rune", "RuneFX", "RuneLight", "RuneRef", "RuneDemoRendering"],
            path: "Sources/Examples/RuneSiteScenes"
        ),
        .executableTarget(
            name: "RuneSketch",
            dependencies: ["Rune", "RuneKit"],
            path: "Sources/Examples/RuneSketch"
        ),
        .executableTarget(
            name: "RuneVideoPlayer",
            dependencies: ["Rune", "RuneKit"],
            path: "Sources/Examples/RuneVideoPlayer"
        ),
        .executableTarget(
            name: "RuneVideoTiles",
            dependencies: ["Rune", "RuneKit"],
            path: "Sources/Examples/RuneVideoTiles"
        ),
        .executableTarget(
            name: "RuneWebHello",
            dependencies: ["Rune"],
            path: "Sources/Examples/RuneWebHello",
            swiftSettings: [.enableExperimentalFeature("Extern", .when(platforms: [.wasi]))]
        ),
        .executableTarget(
            name: "RuneWebShowcase",
            dependencies: ["Rune", "RuneKit", "RuneMotion"],
            path: "Sources/Examples/RuneWebShowcase"
        ),
        .executableTarget(
            name: "RuneRefHashes",
            dependencies: ["RuneRef"],
            path: "Sources/Examples/RuneRefHashes"
        ),
        .executableTarget(
            name: "RuneKitGlyphs",
            dependencies: ["Rune", "RuneKit"],
            path: "Sources/Examples/RuneKitGlyphs"
        ),
        .executableTarget(
            name: "RuneKitScrollX",
            dependencies: ["Rune", "RuneKit"],
            path: "Sources/Examples/RuneKitScrollX"
        ),
        .executableTarget(
            name: "RuneKitTree",
            dependencies: ["Rune", "RuneKit"],
            path: "Sources/Examples/RuneKitTree"
        ),
        .executableTarget(
            name: "RuneScrollKeys",
            dependencies: ["Rune", "RuneMotion"],
            path: "Sources/Examples/RuneScrollKeys"
        ),
        .executableTarget(
            name: "RuneTextGlide",
            dependencies: ["Rune", "RuneMotion"],
            path: "Sources/Examples/RuneTextGlide"
        ),
        .executableTarget(
            name: "RuneTextCoverage",
            dependencies: ["Rune"],
            path: "Sources/Examples/RuneTextCoverage"
        ),
        .executableTarget(
            name: "RuneSlowClick",
            dependencies: ["Rune", "RunePerf"],
            path: "Sources/Examples/RuneSlowClick"
        ),
        .executableTarget(
            name: "RuneKitShortcutRecorder",
            dependencies: ["Rune", "RuneKit"],
            path: "Sources/Examples/RuneKitShortcutRecorder"
        ),
        .executableTarget(
            name: "RuneSticky",
            dependencies: ["Rune"],
            path: "Sources/Examples/RuneSticky"
        ),
        .executableTarget(
            name: "RuneExpressivePress",
            dependencies: ["Rune", "RuneMotion"],
            path: "Sources/Examples/RuneExpressivePress"
        ),
        .executableTarget(
            name: "RuneMotionCurves",
            dependencies: ["RuneMotion"],
            path: "Sources/Examples/RuneMotionCurves"
        ),
        .executableTarget(
            name: "RuneFxFirstGlow",
            dependencies: ["RuneFX", "RuneRef", "Rune"],
            path: "Sources/Examples/RuneFxFirstGlow"
        ),
        .executableTarget(
            name: "RuneFxGallery",
            dependencies: ["RuneFX", "RuneRef", "Rune",
                .target(name: "CRuneGL", condition: .when(platforms: [.macOS, .linux, .windows]))
            ],
            path: "Sources/Examples/RuneFxGallery"
        ),
        .executableTarget(
            name: "RuneLightShaderFirstUse",
            dependencies: ["Rune", "RuneFX", "RuneLight", "RuneRef",
                .target(name: "CRuneGL", condition: .when(platforms: [.macOS, .linux, .windows])),
                .target(name: "CRuneOffscreenGL", condition: .when(platforms: [.macOS, .linux, .windows])),
            ],
            path: "Sources/Examples/RuneLightShaderFirstUse"
        ),
        .executableTarget(
            name: "RuneLightFrameBench",
            dependencies: ["Rune", "RuneFX", "RuneLight", "RuneRef",
                .target(name: "CRuneGL", condition: .when(platforms: [.macOS, .linux, .windows])),
                .target(name: "CRuneOffscreenGL", condition: .when(platforms: [.macOS, .linux, .windows])),
            ],
            path: "Sources/Examples/RuneLightFrameBench"
        ),
        .executableTarget(
            name: "RuneLightDemos",
            dependencies: ["Rune", "RuneLight", "RuneMotion", "RuneRef",
                .target(name: "CRuneGL", condition: .when(platforms: [.macOS, .linux, .windows])),
                .target(name: "CRuneOffscreenGL", condition: .when(platforms: [.macOS, .linux, .windows]))
            ],
            path: "Sources/Examples/RuneLightDemos"
        ),
        .executableTarget(
            name: "RuneLightLive",
            dependencies: ["Rune", "RuneLight", "RuneMotion", "RuneRef",
                .target(name: "CRuneGL", condition: .when(platforms: [.macOS, .linux, .windows])),
                .target(name: "CRuneOffscreenGL", condition: .when(platforms: [.macOS, .linux, .windows]))
            ],
            path: "Sources/Examples/RuneLightLive"
        ),
        .executableTarget(
            name: "RuneLightReel",
            dependencies: ["Rune", "RuneFX", "RuneLight", "RuneRef"],
            path: "Sources/Examples/RuneLightReel"
        ),
        .executableTarget(
            name: "RuneKitDiff",
            dependencies: ["Rune", "RuneKit", "RuneMotion"],
            path: "Sources/Examples/RuneKitDiff"
        ),
        .executableTarget(
            name: "RuneOneSnap",
            dependencies: ["Rune", "RuneMotion"],
            path: "Sources/Examples/RuneOneSnap"
        ),
        .executableTarget(
            name: "RuneCustomTitlebar",
            dependencies: ["Rune"],
            path: "Sources/Examples/RuneCustomTitlebar"
        ),
        .executableTarget(
            name: "RuneKeepStuck",
            dependencies: ["Rune"],
            path: "Sources/Examples/RuneKeepStuck"
        ),
        .executableTarget(
            name: "RuneScrollAnchor",
            dependencies: ["Rune"],
            path: "Sources/Examples/RuneScrollAnchor"
        ),
        .executableTarget(
            name: "RuneGrowthReorder",
            dependencies: ["Rune"],
            path: "Sources/Examples/RuneGrowthReorder"
        ),
        .executableTarget(
            name: "RuneWindowResize",
            dependencies: ["Rune"],
            path: "Sources/Examples/RuneWindowResize"
        ),
        .executableTarget(
            name: "RuneCanvasInput",
            dependencies: ["Rune"],
            path: "Sources/Examples/RuneCanvasInput"
        ),
        .executableTarget(
            name: "RunePopupMenu",
            dependencies: ["Rune"],
            path: "Sources/Examples/RunePopupMenu"
        ),
        .executableTarget(
            name: "RuneMotionBench",
            dependencies: ["RuneMotion"],
            path: "Sources/Examples/RuneMotionBench"
        ),
        .executableTarget(
            name: "RuneInteractionCost",
            dependencies: ["Rune", "RunePerf"],
            path: "Sources/Examples/RuneInteractionCost"
        ),
        .executableTarget(
            name: "RuneRewindCost",
            dependencies: ["Rune", "RunePerf"],
            path: "Sources/Examples/RuneRewindCost"
        ),
        .executableTarget(
            name: "RuneLuauBench",
            dependencies: ["Rune", "RuneLuau"],
            path: "Sources/Examples/RuneLuauBench"
        ),
        .executableTarget(
            name: "RuneCachePanZoom",
            dependencies: ["Rune", "RunePerf"],
            path: "Sources/Examples/RuneCachePanZoom"
        ),
        .executableTarget(
            name: "RuneUploadBench",
            dependencies: ["Rune"],
            path: "Sources/Examples/RuneUploadBench"
        ),
        .executableTarget(
            name: "RuneMetalDispatch",
            dependencies: ["Rune"],
            path: "Sources/Examples/RuneMetalDispatch"
        ),
        .executableTarget(
            name: "RuneTaffyAdapterBench",
            dependencies: ["Rune", "RunePerf", "RuneTaffy"],
            path: "Sources/Examples/RuneTaffyAdapterBench"
        ),
        .executableTarget(
            name: "RuneGpuSprings",
            dependencies: [
                "Rune", "RuneMotion",
                .target(name: "CRuneGL", condition: .when(platforms: [.linux, .windows]))
            ],
            path: "Sources/Examples/RuneGpuSprings"
        ),
        .executableTarget(
            name: "RuneZoomSweep",
            dependencies: ["Rune"],
            path: "Sources/Examples/RuneZoomSweep"
        ),
        .executableTarget(
            name: "RuneTextGpu",
            dependencies: ["Rune"],
            path: "Sources/Examples/RuneTextGpu"
        ),
        .executableTarget(
            name: "RuneTextQuality",
            dependencies: ["Rune"],
            path: "Sources/Examples/RuneTextQuality"
        ),
        .executableTarget(
            name: "RuneTreeSwap",
            dependencies: ["Rune", "RunePerf"],
            path: "Sources/Examples/RuneTreeSwap"
        ),
        .executableTarget(
            name: "RuneLongNote",
            dependencies: ["Rune"],
            path: "Sources/Examples/RuneLongNote"
        ),
        .executableTarget(
            name: "RuneScrollCommits",
            dependencies: ["Rune"],
            path: "Sources/Examples/RuneScrollCommits"
        ),
        .executableTarget(
            name: "RuneKitLayoutTextCost",
            dependencies: ["Rune", "RuneKit"],
            path: "Sources/Examples/RuneKitLayoutTextCost"
        ),
        .executableTarget(
            name: "RuneKitMarkdownResize",
            dependencies: ["Rune", "RuneKit"],
            path: "Sources/Examples/RuneKitMarkdownResize"
        ),
        .executableTarget(
            name: "RuneKitScrollBench",
            dependencies: ["Rune", "RuneKit"],
            path: "Sources/Examples/RuneKitScrollBench"
        ),
        .executableTarget(
            name: "RuneEmbedCost",
            dependencies: ["Rune", "RuneKit"],
            path: "Sources/Examples/RuneEmbedCost"
        ),
        .executableTarget(
            name: "RuneWindowScrollCost",
            dependencies: ["Rune"],
            path: "Sources/Examples/RuneWindowScrollCost"
        ),
        .executableTarget(
            name: "RuneOverlayHudCost",
            dependencies: ["Rune"],
            path: "Sources/Examples/RuneOverlayHudCost"
        ),
        .executableTarget(
            name: "RunePacing",
            dependencies: ["Rune"],
            path: "Sources/Examples/RunePacing"
        ),
        .executableTarget(
            name: "RunePacingOverlay",
            dependencies: ["Rune"],
            path: "Sources/Examples/RunePacingOverlay"
        ),
        .executableTarget(
            name: "RuneMaterialCheck",
            dependencies: ["Rune"],
            path: "Sources/Examples/RuneMaterialCheck"
        ),
        .executableTarget(
            name: "RuneLiveResizeCheck",
            dependencies: ["Rune"],
            path: "Sources/Examples/RuneLiveResizeCheck"
        ),
        .executableTarget(
            name: "RuneSpacesProbe",
            dependencies: ["Rune"],
            path: "Sources/Examples/RuneSpacesProbe"
        ),
        .executableTarget(
            name: "RuneWindowPanel",
            dependencies: ["Rune"],
            path: "Sources/Examples/RuneWindowPanel"
        ),
        .executableTarget(
            name: "RuneMenuProbe",
            dependencies: ["Rune"],
            path: "Sources/Examples/RuneMenuProbe"
        ),
        .executableTarget(
            name: "RuneDockMenuProbe",
            dependencies: ["Rune"],
            path: "Sources/Examples/RuneDockMenuProbe"
        ),
        .executableTarget(
            name: "RuneShortcutProbe",
            dependencies: ["Rune"],
            path: "Sources/Examples/RuneShortcutProbe"
        ),
        .executableTarget(
            name: "RunePinchBench",
            dependencies: ["Rune", "RunePerf"],
            path: "Sources/Examples/RunePinchBench"
        ),
        .executableTarget(
            name: "RuneCoretextCompare",
            dependencies: ["Rune"],
            path: "Sources/Examples/RuneCoretextCompare"
        ),
        .executableTarget(
            name: "RuneOccludedTimer",
            dependencies: ["Rune"],
            path: "Sources/Examples/RuneOccludedTimer"
        ),
        .executableTarget(
            name: "RuneLayerFilterOverlay",
            dependencies: ["Rune"],
            path: "Sources/Examples/RuneLayerFilterOverlay"
        ),
        .executableTarget(
            name: "RuneKitTable",
            dependencies: ["Rune", "RuneKit", "RuneMotion"],
            path: "Sources/Examples/RuneKitTable"
        ),
        .executableTarget(
            name: "RuneKitTabStrip",
            dependencies: ["Rune", "RuneKit", "RuneMotion", "OpenCodeTheme"],
            path: "Sources/Examples/RuneKitTabStrip"
        ),
        .executableTarget(
            name: "RuneKitShell",
            dependencies: ["Rune", "RuneKit", "RuneMotion"],
            path: "Sources/Examples/RuneKitShell"
        ),
        .executableTarget(
            name: "RuneKitRichEditor",
            dependencies: ["Rune", "RuneKit"],
            path: "Sources/Examples/RuneKitRichEditor"
        ),
        .executableTarget(
            name: "RuneWww",
            dependencies: ["Rune", "RuneKit", "RuneMotion"],
            path: "Sources/Examples/RuneWww"
        ),
        .executableTarget(
            name: "RuneStreamingCommitBench",
            dependencies: ["Rune", "RunePerf"],
            path: "Sources/Examples/RuneStreamingCommitBench"
        ),
        .executableTarget(
            name: "RunePopupHost",
            dependencies: ["Rune"],
            path: "Sources/Examples/RunePopupHost"
        ),
        .executableTarget(
            name: "RuneMenuRepeatProfile",
            dependencies: ["Rune"],
            path: "Sources/Examples/RuneMenuRepeatProfile"
        ),
        .executableTarget(
            name: "RuneEmbedWindow",
            dependencies: ["Rune", .target(name: "CRuneLinux", condition: .when(platforms: [.linux])), .target(name: "CRuneWin32", condition: .when(platforms: [.windows]))],
            path: "Sources/Examples/RuneEmbedWindow"
        ),
        .executableTarget(
            name: "RuneIndependentPresent",
            dependencies: ["Rune", "RuneMotion"],
            path: "Sources/Examples/RuneIndependentPresent"
        ),
        .executableTarget(
            name: "RuneGradientTriangleParity",
            dependencies: ["Rune", "RuneMotion", .target(name: "CRuneGL", condition: .when(platforms: [.linux, .windows]))],
            path: "Sources/Examples/RuneGradientTriangleParity"
        ),
        .executableTarget(
            name: "RuneCpuVsSoftwareGpuBench",
            dependencies: ["Rune", "RuneMotion"],
            path: "Sources/Examples/RuneCpuVsSoftwareGpuBench"
        ),
        .executableTarget(
            name: "RuneEffectWarmBench",
            dependencies: ["Rune"],
            path: "Sources/Examples/RuneEffectWarmBench"
        ),
        .executableTarget(
            name: "RuneEffectDamageCost",
            dependencies: ["Rune"],
            path: "Sources/Examples/RuneEffectDamageCost"
        ),
        .executableTarget(
            name: "RuneHoldLayout",
            dependencies: ["Rune", "RuneMotion"],
            path: "Sources/Examples/RuneHoldLayout"
        ),
        .executableTarget(
            name: "RuneMatchedZoom",
            dependencies: ["Rune", "RuneMotion"],
            path: "Sources/Examples/RuneMatchedZoom"
        ),
        .executableTarget(
            name: "RuneOneSnapProof",
            dependencies: ["Rune", "RuneMotion"],
            path: "Sources/Examples/RuneOneSnapProof"
        ),
        .executableTarget(
            name: "RuneVirtualItemsBench",
            dependencies: ["Rune", "RunePerf"],
            path: "Sources/Examples/RuneVirtualItemsBench"
        ),
        .executableTarget(
            name: "RuneFetch",
            dependencies: ["Rune"],
            path: "Sources/Examples/RuneFetch"
        ),
        .target(name: "CRuneHelloFloorBare", cxxSettings: windowsCxxSettings, linkerSettings: [
            .linkedLibrary("user32", .when(platforms: [.windows])),
            .linkedLibrary("gdi32", .when(platforms: [.windows])),
            .linkedLibrary("dwmapi", .when(platforms: [.windows])),
        ]),
        .executableTarget(
            name: "RuneHelloFloorBare",
            dependencies: ["CRuneHelloFloorBare"],
            path: "Sources/Examples/RuneHelloFloorBare",
            linkerSettings: [
                .unsafeFlags(["-Xlinker", "/SUBSYSTEM:WINDOWS", "-Xlinker", "/ENTRY:mainCRTStartup"], .when(platforms: [.windows])),
            ]
        ),
        .executableTarget(
            name: "RuneHelloFloor",
            dependencies: [
                "Rune",
                .target(name: "CRuneHelloFloorBare", condition: .when(platforms: [.windows])),
            ],
            path: "Sources/Examples/RuneHelloFloor"
        ),
        .executableTarget(
            name: "RuneLaunchFloor",
            dependencies: ["Rune"],
            path: "Sources/Examples/RuneLaunchFloor"
        ),
        .target(name: "RuneIOSHello", dependencies: ["Rune"], path: "Sources/Examples/RuneIOSHello"),
        .target(
            name: "RuneAndroidHello",
            dependencies: ["Rune"],
            path: "Sources/Examples/RuneAndroidHello",
            resources: [.copy("AndroidManifest.xml")],
            linkerSettings: [.unsafeFlags(["-Xlinker", "--no-undefined"], .when(platforms: [.android]))]
        ),
        .target(
            name: "RuneAndroidGallery",
            dependencies: ["Rune", "RuneKit", "RuneKitGalleryScene"],
            path: "Sources/Examples/RuneAndroidGallery",
            resources: [.copy("AndroidManifest.xml")],
            linkerSettings: [.unsafeFlags(["-Xlinker", "--no-undefined"], .when(platforms: [.android]))]
        ),
        .executableTarget(
            name: "RuneKitMarkdownLargeBench",
            dependencies: ["Rune", "RuneKit", "RunePerf"],
            path: "Sources/Examples/RuneKitMarkdownLargeBench"
        ),
        .executableTarget(
            name: "RuneKitMarkdownMath",
            dependencies: ["Rune", "RuneKit"],
            path: "Sources/Examples/RuneKitMarkdownMath"
        ),
        .executableTarget(
            name: "RuneKitMermaidSnap",
            dependencies: ["Rune", "RuneKit", "RuneMermaid", "OpenCodeTheme"],
            path: "Sources/Examples/RuneKitMermaidSnap"
        ),
        .executableTarget(
            name: "RuneKitNumberField",
            dependencies: ["Rune", "RuneKit"],
            path: "Sources/Examples/RuneKitNumberField"
        ),
        .executableTarget(
            name: "RuneGpuCompute",
            dependencies: ["Rune",
                .target(name: "CRuneGL", condition: .when(platforms: [.linux, .windows, .android]))
            ],
            path: "Sources/Examples/RuneGpuCompute"
        ),
        .testTarget(name: "RuneEmbedTests", dependencies: ["RuneEmbed", "Rune"]),
        .testTarget(name: "RuneKitCoreTests", dependencies: ["RuneKitCore", "RuneKit", "RuneHeadless"]),
        .executableTarget(name: "RuneEmbedHost", dependencies: ["RuneEmbed", "Rune"], path: "Sources/Examples/RuneEmbedHost"),
        .executableTarget(name: "RuneCaptureViewer", dependencies: ["Rune"], path: "Sources/Examples/RuneCaptureViewer"),
        .testTarget(name: "RunePreviewTests", dependencies: ["RunePreview"]),
        .testTarget(name: "RuneCLITests", dependencies: ["RuneCLI", "Rune", "RunePreview", "RuneRef", "CRuneDev"]),
        .executableTarget(name: "RuneCLI", dependencies: ["Rune", "RunePreview", "RuneRef", "RuneHot", "CRuneDev"], path: "Sources/RuneCLI"),
        .testTarget(name: "RunePsychoScriptTests", dependencies: ["RunePsychoScript", "Rune"]),
        .testTarget(name: "RunePsychoScriptDemoTests", dependencies: ["Rune", "RunePsychoScriptDemo", "RunePsychoScript"]),
        .executableTarget(name: "RunePsychoScriptPanel", dependencies: ["Rune", "RunePsychoScriptDemo"], path: "Sources/Examples/RunePsychoScriptPanel", exclude: ["demo.json"]),
        .executableTarget(name: "RunePsychoScriptBench", dependencies: ["Rune", "RunePsychoScriptDemo"], path: "Sources/Examples/RunePsychoScriptBench"),
        .testTarget(name: "RuneReactPortTests", dependencies: ["RuneReactPort", "Rune"]),
        .executableTarget(name: "RuneReactPort", dependencies: ["Rune"], path: "Sources/Examples/RuneReactPort"),
        .testTarget(name: "RuneElectronPortTests", dependencies: ["RuneElectronPort", "Rune"]),
        .executableTarget(name: "RuneElectronPort", dependencies: ["Rune", "RuneNotify"], path: "Sources/Examples/RuneElectronPort", exclude: ["demo.json"]),
        .executableTarget(name: "RunePerfPanel", dependencies: ["Rune", "RunePerfMonitor", "RunePerf"], path: "Sources/Examples/RunePerfPanel"),
        .testTarget(name: "RuneJustifyTests", dependencies: ["RuneJustify"]),
        .testTarget(
            name: "RuneMotionTests",
            dependencies: ["RuneMotion"],
            path: "Tests/RuneMotionTests"
        ),
        .testTarget(
            name: "RuneRefTests",
            dependencies: ["RuneRef", "Rune", "RuneRefCLI"],
            path: "Tests/RuneRefTests"
        ),
        .testTarget(
            name: "RuneI18nTests",
            dependencies: ["RuneI18n"],
            path: "Tests/RuneI18nTests"
        ),
        .target(name: "CRuneTestSockets", path: "Tests/Support/CRuneTestSockets", linkerSettings: [
            .linkedLibrary("ws2_32", .when(platforms: [.windows])),
            .linkedFramework("CoreFoundation", .when(platforms: [.macOS]))
        ]),
        .testTarget(
            name: "RuneTests",
            dependencies: [
                "Rune", "RuneMotion", "RuneRef", "RunePerf", "RuneI18n", "CRuneDesktopText", "CRuneBrotli",
                .target(name: "CRuneTestSockets", condition: .when(platforms: [.macOS, .iOS, .tvOS, .visionOS, .linux, .windows])),
                .target(name: "CRuneOffscreenGL", condition: .when(platforms: [.macOS, .linux, .windows]))
            ],
            path: "Tests/RuneTests",
            resources: [.copy("Fixtures")]
        ),
        .target(
            name: "LargeViewFixtures",
            dependencies: ["Rune", "RuneKit"],
            path: "Tests/Support/LargeViews/Sources/LargeViewFixtures"
        ),
        .testTarget(
            name: "RuneKitTests",
            dependencies: ["LargeViewFixtures", "RuneKit", "Rune", "RuneI18n", "RuneRef", "RuneHighlights", "RuneMermaid", "RunePerf"],
            path: "Tests/RuneKitTests"
        ),
        .testTarget(name: "RuneSpeechTests", dependencies: ["RuneSpeech"]),
        .testTarget(
            name: "RuneNotifyTests",
            dependencies: ["RuneNotify", "CRuneNotify"],
            path: "Tests/RuneNotifyTests"
        ),
        .testTarget(
            name: "RuneMacTests",
            dependencies: ["RuneMac", "RuneNotify"],
            path: "Tests/RuneMacTests"
        ),
        .testTarget(
            name: "RunePerfMonitorTests",
            dependencies: ["RunePerfMonitor", "Rune", "RunePerf", "RuneRef"]
        ),
        .testTarget(
            name: "RunePerfTests",
            dependencies: ["RunePerf", "CRuneProcwatch"],
            path: "Tests/RunePerfTests"
        ),
        .testTarget(
            name: "RuneHighlightsTests",
            dependencies: ["RuneHighlights"],
            path: "Tests/RuneHighlightsTests"
        ),
        .testTarget(
            name: "RuneFXTests",
            dependencies: ["RuneFX", "RuneMotion", "Rune",
                .target(name: "CRuneGL", condition: .when(platforms: [.macOS, .linux, .windows])),
                .target(name: "CRuneOffscreenGL", condition: .when(platforms: [.macOS, .linux, .windows]))
            ],
            path: "Tests/RuneFXTests",
            resources: [
                .copy("Fixtures/upstream-fx-packed.json"),
                .copy("Fixtures/upstream-fx-gpu.rgba.gz")
            ]
        ),
        .testTarget(
            name: "RuneLightTests",
            dependencies: ["RuneLight", "RuneFX", "Rune",
                .target(name: "CRuneOffscreenGL", condition: .when(platforms: [.macOS, .linux, .windows]))
            ],
            path: "Tests/RuneLightTests"
        ),
        .testTarget(
            name: "RuneKnobsTests",
            dependencies: ["RuneKnobs", "Rune"],
            path: "Tests/RuneKnobsTests"
        ),
        .testTarget(
            name: "RuneMermaidTests",
            dependencies: ["RuneMermaid", "Rune"],
            path: "Tests/RuneMermaidTests"
        ),
        .testTarget(
            name: "OpenCodeThemeTests",
            dependencies: ["OpenCodeTheme", "Rune", "RuneKit"],
            path: "Tests/OpenCodeThemeTests",
            exclude: ["Fixtures"]
        ),
        .testTarget(
            name: "RuneTaffyTests",
            dependencies: ["RuneTaffy"],
            path: "Tests/RuneTaffyTests"
        ),
        .testTarget(
            name: "RuneLuauTests",
            dependencies: ["RuneLuau", "Rune"],
            path: "Tests/RuneLuauTests"
        ),
        .testTarget(
            name: "RuneRegisterTests",
            dependencies: ["RuneRegister"],
            path: "Tests/RuneRegisterTests"
        ),
        .testTarget(
            name: "RuneStagingTests",
            dependencies: ["RuneStaging"],
            path: "Tests/RuneStagingTests"
        ),
        .testTarget(
            name: "RuneParityTests",
            dependencies: ["RuneParityCLI", "RuneRef", "Rune"],
            path: "Tests/RuneParityTests"
        ),
        .testTarget(
            name: "RuneExamplesTests",
            dependencies: [
                "RuneDemoRendering",
                "RuneFX",
                "RuneLight",
                "Rune",
                "RuneKit",
                "RuneKnobs",
                "RuneMotion",
                "RuneRef",
                "RuneHello",
                "RuneTodo",
                "RuneSettings",
                "RuneFrostedBar",
                "RuneMatched",
                "RuneKnobsDemo",
                "RuneLab",
                "RuneBackground",
                "RuneOverlay",
                "RuneOverlayLab",
                "RuneGlassPanel",
                "RuneVideoPlayer",
                "RuneVideoTiles",
                "RuneShowreel",
                "RuneCursedSettings",
                "RuneMotionBento",
                "RuneSketch",
                "RuneKitGallery",
                "RuneRichClipboard",
                "RuneDragOut",
                "RuneDropFiles",
                "RuneRefHashes",
                "RuneKitGlyphs",
                "RuneKitScrollX",
                "RuneKitTree",
                "RuneScrollKeys",
                "RuneTextGlide",
                "RuneTextCoverage",
                "RuneSlowClick",
                "RuneKitShortcutRecorder",
                "RuneSticky",
                "RuneExpressivePress",
                "RuneMotionCurves",
                "RuneKitDiff",
                "RuneOneSnap",
                "RuneCustomTitlebar",
                "RuneKeepStuck",
                "RuneScrollAnchor",
                "RuneGrowthReorder",
                "RuneWindowResize",
                "RuneCanvasInput",
                "RuneShapes",
                "RuneLuauPanel",
                "RuneLuau",
                "RuneLiveValues",
                "RunePlayground",
                "RuneGlassCard",
                "RunePopupMenu",
                "RuneMotionBench",
                "RuneInteractionCost",
                "RuneRewindCost",
                "RuneLuauBench",
                "RuneCachePanZoom",
                "RuneUploadBench",
                "RuneMetalDispatch",
                "RuneTaffyAdapterBench",
                "RuneGpuSprings",
                "RuneZoomSweep",
                "RuneTextGpu",
                "RuneTreeSwap",
                "RuneLongNote",
                "RuneScrollCommits",
                "RuneKitLayoutTextCost",
                "RuneKitMarkdownResize",
                "RuneKitScrollBench",
                "RuneEmbedCost",
                "RuneWindowScrollCost",
                "RuneOverlayHudCost",
                "RunePacing",
                "RunePacingOverlay",
                "RuneMaterialCheck",
                "RuneLiveResizeCheck",
                "RuneSpacesProbe",
                "RuneWindowPanel",
                "RuneMenuProbe",
                "RuneDockMenuProbe",
                "RuneShortcutProbe",
                "RuneFxFirstGlow",
                "RuneFxGallery",
                "RuneLightShaderFirstUse",
                "RuneLightFrameBench",
                "RuneLightDemos",
                "RuneLightLive",
                "RuneLightReel",
                "RunePinchBench",
                "RuneCoretextCompare",
                "RuneOccludedTimer",
                "RuneLayerFilterOverlay",
                "RuneOdometer",
                "RuneKitTable",
                "RuneKitTabStrip",
                "RuneKitShell",
                "RuneKitRichEditor",
                "RuneWww",
                "RuneLauncher",
                "RuneSiteScenes",
                "OpenCodeTheme",
                "RuneStreamingCommitBench",
                "RunePopupHost",
                "RuneMenuRepeatProfile",
                "RuneEmbedWindow",
                "RuneIndependentPresent",
                "RuneGradientTriangleParity",
                "RuneCpuVsSoftwareGpuBench",
                "RuneEffectWarmBench",
                "RuneHoldLayout",
                "RuneMatchedZoom",
                "RuneOneSnapProof",
                "RuneVirtualItemsBench",
                "RuneFetch",
                "RuneHelloFloor",
                "RuneLaunchFloor",
                "RuneIOSHello",
                "RuneAndroidHello",
                "RuneMermaid",
                "RuneKitGalleryScene",
                "RuneAndroidGallery",
                "RuneKitMarkdownLargeBench",
                "RuneKitMarkdownMath",
                "RuneKitMermaidSnap",
                "RuneKitNumberField",
                "RuneGpuCompute",
            ],
            path: "Tests/RuneExamplesTests"
        ),
        .testTarget(
            name: "RuneHotTests",
            dependencies: ["Rune", "RuneHot", "RuneRegister"],
            path: "Tests/RuneHotTests"
        ),
    ],
    swiftLanguageModes: [.v6]
)
