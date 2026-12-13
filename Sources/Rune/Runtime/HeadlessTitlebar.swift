/// The creation-time chrome survives temporary view overrides. The resolved geometry can change
/// on a later frame, including when the app changes its reading direction.
struct HeadlessTitlebar: Equatable, Sendable {
    enum Platform: Equatable, Sendable {
        case windows, macOS, other
        static var current: Self {
            #if os(Windows)
            .windows
            #elseif os(macOS)
            .macOS
            #else
            .other
            #endif
        }
    }
    let chrome: Chrome
    let titlebar: Titlebar?
    let borderless: Bool
    let platform: Platform
}

extension Runtime {
    @discardableResult
    func setHeadlessChrome(_ chrome: Chrome, titlebar: Titlebar?, borderless: Bool,
                           platform: HeadlessTitlebar.Platform = .current) -> Chrome {
        let borderless = borderless || chrome.borderless
        let headless = HeadlessTitlebar(chrome: chrome, titlebar: borderless ? nil : titlebar,
                                        borderless: borderless, platform: platform)
        kitHooks.titlebar.headless = headless.titlebar == nil ? nil : headless
        setBaseTitlebar(headless.titlebar)
        refreshHeadlessChrome(headless)
        return kitHooks.titlebar.headlessChrome
    }

    func refreshHeadlessChrome(_ base: HeadlessTitlebar, rtl: Bool = RuneLabels.shared.isRTL) {
        let resolved = Chrome.resolvedHeadless(base: base.chrome, titlebar: base.titlebar,
                                               borderless: base.borderless, override: viewTitlebarOverride)
        kitHooks.titlebar.headlessChrome = resolved
        let inset = resolved.titlebarInset()
        setTitlebarInset(inset)
        let titlebar = base.titlebar.map { viewTitlebarOverride.over($0) }
        let caption = base.platform == .windows ? titlebar.map {
            TitlebarCaption(height: $0.height, hidden: !$0.hasControls, mirrored: rtl)
        } : nil
        let lights = base.platform == .macOS ? inset : 0
        let buttons = caption?.width(scale: windowScale()) ?? 0
        let height = base.platform == .other ? 0 : titlebar?.height ?? 0
        let top = windowChromeInsets().top
        setChromeInsets(ChromeInsets(leading: rtl ? buttons : lights, trailing: rtl ? lights : buttons,
                                     height: height, top: top))
        setCaption(caption)
    }

    var headlessChromeCurrent: Chrome { kitHooks.titlebar.headlessChrome }
}
