/// The role spellings accepted by Rune bindings and the corresponding
/// semantics used by the native tree, document export and web mirror.
struct AccessibilityRoleSpec: Sendable {
    let name: String
    let role: ElementRole
    let tag: String?
    let containerARIA: String?
    let controlARIA: String?
    let defaultLive: LiveRegion?
    let warnNameless: Bool
    let takesPointer: Bool

    private init(_ name: String, _ role: ElementRole, tag: String? = nil, container: Bool = false,
                 control: Bool = false, webControl: Bool = false, live: LiveRegion? = nil, warn: Bool = false, pointer: Bool = false) {
        self.name = name
        self.role = role
        self.tag = container || live != nil ? "div" : tag
        containerARIA = container || live != nil ? name : nil
        controlARIA = control || webControl ? name : nil
        defaultLive = live
        warnNameless = warn || control
        takesPointer = pointer || control
    }

    private static let entries: [Self] = [
        .init("group", .group),
        .init("text", .text),
        .init("button", .button, warn: true, pointer: true),
        .init("icon", .icon),
        .init("image", .image),
        .init("textbox", .textInput, pointer: true),
        .init("slider", .slider, control: true),
        .init("option", .option, control: true),
        .init("list", .list, tag: "ul"),
        .init("listbox", .listbox, container: true),
        .init("dialog", .dialog, container: true),
        .init("listitem", .listItem, tag: "li"),
        .init("list-marker", .text),
        .init("heading", .heading),
        .init("tab", .tab, control: true),
        .init("region", .region, tag: "section"),
        .init("alert", .alert, live: .assertive),
        .init("mark", .mark),
        .init("switch", .switchControl, control: true),
        .init("link", .link, warn: true, pointer: true),
        .init("menuitem", .menuItem, control: true),
        .init("radio", .radio, control: true),
        .init("menu", .menu, container: true),
        .init("status", .status, live: .polite),
        .init("tree", .tree, container: true),
        .init("main", .main, tag: "main"),
        .init("row", .row, container: true),
        .init("treeitem", .treeItem, webControl: true, warn: true),
        .init("checkbox", .checkbox, control: true),
        .init("toolbar", .toolbar, container: true),
        .init("radiogroup", .radiogroup, container: true),
        .init("progressbar", .progress),
        .init("note", .note),
        .init("combobox", .combobox, control: true),
        .init("gridcell", .gridCell, container: true),
        .init("code", .code),
        .init("columnheader", .columnHeader, container: true),
        .init("separator", .separator),
        .init("tablist", .tabList, container: true),
        .init("segment", .radio, warn: true),
        .init("window", .window),
        .init("navigation", .navigation, tag: "nav"),
        .init("grid", .grid, container: true),
        .init("none", .presentation),
        .init("img", .image),
        .init("tooltip", .tooltip),
        .init("canvas", .canvas),
        .init("document", .document),
        .init("figure", .figure, tag: "figure"),
        .init("table", .table, container: true),
        .init("search", .search, container: true),
        .init("searchbox", .searchbox, pointer: true),
        .init("complementary", .complementary, tag: "aside"),
        .init("blockquote", .blockquote),
        .init("menuitemcheckbox", .menuItemCheckbox, control: true),
        .init("menuitemradio", .menuItemRadio, control: true),
        .init("scrollbar", .group, control: true),
        .init("spinbutton", .spinbutton, control: true),
        .init("tabpanel", .tabPanel, container: true),
        .init("article", .article, tag: "article"),
        .init("terminal", .terminal),
        .init("banner", .banner, tag: "header"),
        .init("form", .form, container: true),
        .init("contentinfo", .contentInfo, tag: "footer"),
        .init("alertdialog", .alertDialog, container: true),
        .init("log", .group, live: .polite),
        .init("feed", .group, container: true),
        .init("toggle", .button, warn: true),
        .init("swatch", .button, warn: true),
        .init("sidebar-toggle", .button, warn: true),
        .init("segmented", .radiogroup),
        .init("section-header", .heading),
        .init("label", .text),
        .init("paragraph", .text),
        .init("sidebar-list", .list),
        .init("treegrid", .treeGrid, container: true),
        .init("rowgroup", .rowGroup, container: true),
        .init("cell", .cell, container: true),
        .init("rowheader", .rowHeader, container: true),
        .init("menubar", .menuBar, container: true),
        .init("timer", .timer),
        .init("meter", .meter),
        .init("description-list", .descriptionList, tag: "dl"),
        .init("term", .term, tag: "dt"),
        .init("definition", .definition, tag: "dd"),
        .init("sidebar-grip", .separator),
        .init("presentation", .presentation),
    ]

    static let byName: [String: Self] = Dictionary(uniqueKeysWithValues: entries.map { ($0.name, $0) })

    static func name(of role: ElementRole) -> String {
        switch role {
        case .menuItemCheckbox: "menuitemcheckbox"
        case .menuItemRadio: "menuitemradio"
        default: role.rawValue
        }
    }
}

extension AccessibilityRoleRules {
    /// Returns the canonical Rune role for an exact lowercase name.
    /// This is the strict lookup for scripts and bindings. Swift's string
    /// `El.role` convenience also accepts surrounding whitespace and other case.
    public static func internRole(_ name: String) -> String? {
        AccessibilityRoleSpec.byName[name]?.name
    }
}
