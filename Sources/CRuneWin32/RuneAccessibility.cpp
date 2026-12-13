#include "RuneAccessibility.h"
#ifdef _WIN32
#define NOMINMAX
#include <windows.h>
#include <commctrl.h>
#include <oleauto.h>
#include <uiautomation.h>
#include "RuneTextProvider.hpp"
#include "RuneScrollAxis.hpp"
#include "WindowRedraw.h"

#include <algorithm>
#include <atomic>
#include <cstdlib>
#include <cwchar>
#include <cstring>
#include <deque>
#include <memory>
#include <mutex>
#include <string>
#include <unordered_map>
#include <unordered_set>
#include <utility>
#include <vector>

namespace {
// UIAutomationCoreApi.h in MinGW exposes the property identifiers but not
// the corresponding LandmarkType and HeadingLevel enum constants.
#if defined(__MINGW32__)
constexpr int firstHeadingLevel = 80051;
constexpr int customLandmarkID = 80000;
constexpr int formLandmarkID = 80001;
constexpr int mainLandmarkID = 80002;
constexpr int navigationLandmarkID = 80003;
constexpr int searchLandmarkID = 80004;
#else
constexpr int firstHeadingLevel = HeadingLevel1;
constexpr int customLandmarkID = UIA_CustomLandmarkTypeId;
constexpr int formLandmarkID = UIA_FormLandmarkTypeId;
constexpr int mainLandmarkID = UIA_MainLandmarkTypeId;
constexpr int navigationLandmarkID = UIA_NavigationLandmarkTypeId;
constexpr int searchLandmarkID = UIA_SearchLandmarkTypeId;
#endif

struct Node {
    int id = 0, parent = -1, control = UIA_WindowControlTypeId;
    std::wstring key, role, name, help, value, shortcut;
    UiaRect rect{};
    bool focusable = false, disabled = false, secure = false, readOnly = true, modal = false;
    bool pressable = false, settable = false, hasRange = false, scrollItem = false, contextMenu = false;
    int toggle = -1, live = 0, selected = -1, expanded = -1;
    int level = 0, position = 0, size = 0;
    int rowCount = -1, columnCount = -1;
    int rowIndex = -1, columnIndex = -1;
    int rowSpan = 1, columnSpan = 1;
    double minimum = 0, maximum = 0, number = 0, step = 0;
    std::shared_ptr<const RuneScrollMetrics> scroll;
    const RuneScrollMetrics &scrollMetrics() const {
        static const RuneScrollMetrics empty{};
        return scroll ? *scroll : empty;
    }
    int selectionContainer = -1;
    int containingGrid = -1;
    int effectiveRowIndex = -1;
    std::vector<int> children;
    int anchor = 0, caret = 0;
    std::shared_ptr<RuneUiaTextContent> field;
    const std::wstring &valueText() const { return field ? field->text : value; }
    bool isDialog() const { return role == L"dialog" || role == L"alertdialog"; }
    bool isTableRole() const { return role == L"table" || role == L"grid" || role == L"treegrid"; }
    bool isTable() const { return isTableRole() && rowCount >= 0 && columnCount >= 0; }
    bool isTableCellRole() const {
        return role == L"cell" || role == L"gridcell" || role == L"columnheader" || role == L"rowheader";
    }
    bool isTableCell() const { return isTableCellRole() && effectiveRowIndex >= 0 && columnIndex >= 0; }
    bool supportsGridItem() const { return isTableCell() && containingGrid >= 0; }
    bool isSelector() const {
        return role == L"combobox" || role == L"grid" || role == L"listbox" ||
               role == L"menu" || role == L"menubar" || role == L"radiogroup" ||
               role == L"tablist" || role == L"toolbar" || role == L"tree" || role == L"treegrid";
    }
    bool isRadio() const { return role == L"radio" || role == L"menu-item-radio"; }
    bool supportsSelectionItem() const {
        if (isRadio()) return toggle == ToggleState_Off || toggle == ToggleState_On;
        return role == L"gridcell" || (selected >= 0 &&
            (role == L"listitem" || role == L"option" || role == L"tab" || role == L"treeitem"));
    }
    bool isSelected() const { return isRadio() ? toggle == ToggleState_On : selected == 1; }
    // AccessKit's container traversal stops at item-like descendants. Cells and rows are transparent here.
    bool isItemLike() const {
        return isRadio() || role == L"listitem" || role == L"menuitem" || role == L"tab" ||
               role == L"menu-item-check-box" || role == L"treeitem" || role == L"option";
    }
    int headingLevel() const { return role == L"heading" ? firstHeadingLevel + std::min(level > 0 ? level : 2, 9) - 1 : 0; }
    const wchar_t *customLandmark() const {
        if (role == L"banner") return L"banner";
        if (role == L"complementary") return L"complementary";
        if (role == L"contentinfo") return L"content information";
        if (role == L"region" && !name.empty()) return L"region";
        return L"";
    }
    int landmarkType() const {
        if (role == L"main") return mainLandmarkID;
        if (role == L"navigation") return navigationLandmarkID;
        if (role == L"search") return searchLandmarkID;
        if (role == L"form" && !name.empty()) return formLandmarkID;
        return *customLandmark() ? customLandmarkID : 0;
    }
};
struct Tree {
    std::unordered_map<int, Node> nodes;
    int focused = 0;
};
struct Action {
    int id, kind;
    std::wstring text;
    double number;
    int start = 0, end = 0;
    std::shared_ptr<const RuneUiaTextContent> selectionText;
    RuneUiaScrollRequest scroll{};
};
// GetFocus is relative to the calling thread's input queue. Capture it on
// the window thread, never on an arbitrary UI Automation provider thread.
bool nativeFocus(HWND hwnd) {
    return hwnd && GetForegroundWindow() == hwnd && GetFocus() == hwnd;
}

class Provider;
struct Window {
    std::mutex lock;
    HWND hwnd;
    bool active = false, focused = false;
    std::atomic<bool> disconnected{false};
    std::shared_ptr<const Tree> tree;
    std::deque<Action> actions;
    std::unordered_set<Provider *> providers;
    explicit Window(HWND h) : hwnd(h), focused(nativeFocus(h)) {
        auto initial = std::make_shared<Tree>();
        initial->nodes.emplace(0, Node{});
        tree = initial;
    }
};

// Providers retained by an out-of-process client keep the snapshot alive, never the Swift runtime.
struct Snapshot {
    HWND hwnd = nullptr;
    bool focused = false;
    std::shared_ptr<const Tree> tree;
    const Node *node = nullptr;
    Snapshot(Window &window, int id) {
        if (window.disconnected.load(std::memory_order_acquire)) return;
        std::lock_guard<std::mutex> lock(window.lock);
        if (window.disconnected.load(std::memory_order_acquire)) return;
        hwnd = window.hwnd;
        focused = window.focused;
        tree = window.tree;
        const auto found = tree->nodes.find(id);
        if (hwnd && found != tree->nodes.end()) node = &found->second;
    }
};
std::wstring wide(const char *utf8) {
    if (!utf8 || !*utf8) return {};
    const int bytes = static_cast<int>(strlen(utf8));
    const int count = MultiByteToWideChar(CP_UTF8, 0, utf8, bytes, nullptr, 0);
    std::wstring result(count, L'\0');
    if (count) MultiByteToWideChar(CP_UTF8, 0, utf8, bytes, &result[0], count);
    return result;
}
int controlType(const std::string &role) {
    static const std::unordered_map<std::string, int> types = {
        {"scroll-view", UIA_PaneControlTypeId},
        {"text", UIA_TextControlTypeId}, {"heading", UIA_TextControlTypeId},
        {"button", UIA_ButtonControlTypeId}, {"checkbox", UIA_CheckBoxControlTypeId},
        {"switch", UIA_ButtonControlTypeId}, {"radio", UIA_RadioButtonControlTypeId},
        {"tab", UIA_TabItemControlTypeId}, {"tablist", UIA_TabControlTypeId},
        {"textbox", UIA_EditControlTypeId}, {"searchbox", UIA_EditControlTypeId}, {"password-input", UIA_EditControlTypeId},
        {"multiline-text-input", UIA_EditControlTypeId}, {"slider", UIA_SliderControlTypeId},
        {"spinbutton", UIA_SpinnerControlTypeId}, {"article", UIA_GroupControlTypeId},
        {"terminal", UIA_DocumentControlTypeId}, {"document", UIA_DocumentControlTypeId},
        {"window", UIA_WindowControlTypeId}, {"canvas", UIA_ImageControlTypeId},
        {"tabpanel", UIA_PaneControlTypeId}, {"rowgroup", UIA_GroupControlTypeId},
        {"timer", UIA_TextControlTypeId}, {"meter", UIA_ProgressBarControlTypeId},
        {"paragraph", UIA_TextControlTypeId}, {"list-marker", UIA_TextControlTypeId},
        {"scroll-bar", UIA_ScrollBarControlTypeId}, {"log", UIA_GroupControlTypeId},
        {"progressbar", UIA_ProgressBarControlTypeId}, {"listitem", UIA_ListItemControlTypeId},
        {"option", UIA_ListItemControlTypeId}, {"list", UIA_ListControlTypeId},
        {"listbox", UIA_ListControlTypeId}, {"dialog", UIA_WindowControlTypeId},
        {"alertdialog", UIA_WindowControlTypeId}, {"alert", UIA_TextControlTypeId},
        {"menubar", UIA_MenuBarControlTypeId}, {"menu", UIA_MenuControlTypeId}, {"menuitem", UIA_MenuItemControlTypeId},
        {"menu-item-check-box", UIA_CheckBoxControlTypeId}, {"menu-item-radio", UIA_RadioButtonControlTypeId}, {"img", UIA_ImageControlTypeId},
        {"icon", UIA_ImageControlTypeId}, {"separator", UIA_SeparatorControlTypeId},
        {"combobox", UIA_ComboBoxControlTypeId}, {"tree", UIA_TreeControlTypeId},
        {"treeitem", UIA_TreeItemControlTypeId}, {"grid", UIA_DataGridControlTypeId},
        {"treegrid", UIA_DataGridControlTypeId},
        {"row", UIA_DataItemControlTypeId}, {"gridcell", UIA_DataItemControlTypeId},
        {"cell", UIA_DataItemControlTypeId}, {"rowheader", UIA_DataItemControlTypeId},
        {"columnheader", UIA_DataItemControlTypeId}, {"tooltip", UIA_ToolTipControlTypeId},
        {"link", UIA_HyperlinkControlTypeId}, {"toolbar", UIA_ToolBarControlTypeId},
        {"splitter", UIA_SeparatorControlTypeId}, {"status", UIA_StatusBarControlTypeId},
        {"table", UIA_TableControlTypeId}, {"mark", UIA_TextControlTypeId},
        {"code", UIA_TextControlTypeId}, {"blockquote", UIA_GroupControlTypeId}
    };
    const auto found = types.find(role);
    return found == types.end() ? UIA_GroupControlTypeId : found->second;
}
// UIA requires screen coordinates in physical pixels, also on a query from a DPI-unaware client.
struct WindowDpi {
    DPI_AWARENESS_CONTEXT previous;
    explicit WindowDpi(HWND hwnd) : previous(SetThreadDpiAwarenessContext(GetWindowDpiAwarenessContext(hwnd))) {}
    ~WindowDpi() { if (previous) SetThreadDpiAwarenessContext(previous); }
};
bool contains(UiaRect r, double x, double y) {
    return x >= r.left && x < r.left + r.width && y >= r.top && y < r.top + r.height;
}
int hit(const Tree &tree, const Node &node, double x, double y) {
    // Paint order is back to front. Children may extend beyond an unclipped parent.
    for (auto it = node.children.rbegin(); it != node.children.rend(); ++it) {
        int child = hit(tree, tree.nodes.at(*it), x, y);
        if (child >= 0) return child;
    }
    return contains(node.rect, x, y) ? node.id : -1;
}
HRESULT stringProperty(VARIANT *out, const std::wstring &s) {
    out->bstrVal = SysAllocStringLen(s.data(), static_cast<UINT>(s.size()));
    if (!out->bstrVal) return E_OUTOFMEMORY;
    out->vt = VT_BSTR;
    return S_OK;
}
HRESULT boolProperty(VARIANT *out, bool value) {
    out->vt = VT_BOOL;
    out->boolVal = value ? VARIANT_TRUE : VARIANT_FALSE;
    return S_OK;
}
HRESULT doubleProperty(VARIANT *out, double value) {
    out->vt = VT_R8;
    out->dblVal = value;
    return S_OK;
}
HRESULT intProperty(VARIANT *out, int value) {
    out->vt = VT_I4;
    out->lVal = value;
    return S_OK;
}
bool supports(const Node &n, PATTERNID pattern) {
    if (pattern == UIA_WindowPatternId) return n.isDialog();
    if (pattern == UIA_GridPatternId || pattern == UIA_TablePatternId) return n.isTable();
    if (pattern == UIA_GridItemPatternId || pattern == UIA_TableItemPatternId) return n.supportsGridItem();
    if (pattern == UIA_ScrollPatternId) return n.scrollMetrics().available();
    if (pattern == UIA_ScrollItemPatternId) return n.scrollItem;
    if (pattern == UIA_InvokePatternId) return n.pressable && n.toggle < 0 && n.selected < 0 && n.expanded < 0 &&
        n.control != UIA_EditControlTypeId && n.role != L"treeitem" && n.role != L"combobox";
    if (pattern == UIA_TogglePatternId) return n.toggle >= 0 && !n.supportsSelectionItem();
    if (pattern == UIA_ExpandCollapsePatternId) return n.expanded >= 0 && n.pressable;
    if (pattern == UIA_SelectionPatternId) return n.isSelector();
    if (pattern == UIA_SelectionItemPatternId) return n.supportsSelectionItem();
    if (pattern == UIA_TextPatternId || pattern == UIA_TextPattern2Id) return n.field && !n.secure;
    if (pattern == UIA_ValuePatternId) return n.control == UIA_EditControlTypeId;
    if (pattern == UIA_RangeValuePatternId) return n.hasRange;
    return false;
}

int findGridItem(const Tree &tree, const Node &container, int row, int column) {
    for (int childId : container.children) {
        const auto found = tree.nodes.find(childId);
        if (found == tree.nodes.end()) continue;
        const Node &child = found->second;
        if (child.isTableCell()) {
            const int r = child.effectiveRowIndex;
            const int c = child.columnIndex;
            const int h = std::max(1, child.rowSpan);
            const int w = std::max(1, child.columnSpan);
            if (row >= r && row - r < h && column >= c && column - c < w) return child.id;
        } else if (!child.isTable()) {
            const int nested = findGridItem(tree, child, row, column);
            if (nested >= 0) return nested;
        }
    }
    return -1;
}

// Simple2 adds ShowContextMenu. Older MinGW releases only define Simple.
#ifdef __IRawElementProviderSimple2_INTERFACE_DEFINED__
using RuneSimpleProvider = IRawElementProviderSimple2;
#else
using RuneSimpleProvider = IRawElementProviderSimple;
#endif

class Provider final : public RuneSimpleProvider, public IRawElementProviderFragment,
    public IRawElementProviderFragmentRoot, public IInvokeProvider, public IToggleProvider,
    public IValueProvider, public IRangeValueProvider, public IExpandCollapseProvider,
    public ISelectionProvider, public ISelectionItemProvider, public IScrollItemProvider, public IScrollProvider,
    public IWindowProvider, public IGridProvider, public IGridItemProvider,
    public ITableProvider, public ITableItemProvider, public RuneUiaTextSource {
    std::atomic<ULONG> refs{1};
    std::shared_ptr<Window> window;
    int id;
public:
    Provider(std::shared_ptr<Window> owner, int nodeId) : window(std::move(owner)), id(nodeId) {
        if (window) {
            std::lock_guard<std::mutex> lock(window->lock);
            window->providers.insert(this);
        }
    }
    ~Provider() {
        if (window) {
            std::lock_guard<std::mutex> lock(window->lock);
            window->providers.erase(this);
        }
    }
    bool hasSoleReference() const { return refs.load(std::memory_order_acquire) == 1; }
    bool tryAddRef() {
        ULONG current = refs.load(std::memory_order_relaxed);
        while (current != 0) {
            if (refs.compare_exchange_weak(current, current + 1, std::memory_order_acq_rel, std::memory_order_relaxed)) {
                return true;
            }
        }
        return false;
    }
    ULONG STDMETHODCALLTYPE AddRef() override { return ++refs; }
    ULONG STDMETHODCALLTYPE Release() override {
        const auto count = --refs;
        if (!count) delete this;
        return count;
    }
    HRESULT STDMETHODCALLTYPE QueryInterface(REFIID iid, void **out) override {
        if (!out) return E_POINTER;
        *out = nullptr;
        if (iid == __uuidof(IUnknown) || iid == __uuidof(IRawElementProviderSimple))
            *out = static_cast<IRawElementProviderSimple *>(this);
#ifdef __IRawElementProviderSimple2_INTERFACE_DEFINED__
        else if (iid == __uuidof(IRawElementProviderSimple2)) *out = static_cast<IRawElementProviderSimple2 *>(this);
#endif
        else if (iid == __uuidof(IRawElementProviderFragment)) *out = static_cast<IRawElementProviderFragment *>(this);
        else if (iid == __uuidof(IRawElementProviderFragmentRoot) && id == 0) *out = static_cast<IRawElementProviderFragmentRoot *>(this);
        else if (iid == __uuidof(IInvokeProvider)) *out = static_cast<IInvokeProvider *>(this);
        else if (iid == __uuidof(IToggleProvider)) *out = static_cast<IToggleProvider *>(this);
        else if (iid == __uuidof(IValueProvider)) *out = static_cast<IValueProvider *>(this);
        else if (iid == __uuidof(IRangeValueProvider)) *out = static_cast<IRangeValueProvider *>(this);
        else if (iid == __uuidof(IExpandCollapseProvider)) *out = static_cast<IExpandCollapseProvider *>(this);
        else if (iid == __uuidof(ISelectionProvider)) *out = static_cast<ISelectionProvider *>(this);
        else if (iid == __uuidof(ISelectionItemProvider)) *out = static_cast<ISelectionItemProvider *>(this);
        else if (iid == __uuidof(IScrollProvider)) *out = static_cast<IScrollProvider *>(this);
        else if (iid == __uuidof(IScrollItemProvider)) *out = static_cast<IScrollItemProvider *>(this);
        else if (iid == __uuidof(IWindowProvider)) *out = static_cast<IWindowProvider *>(this);
        else if (iid == __uuidof(ITableProvider)) *out = static_cast<ITableProvider *>(this);
        else if (iid == __uuidof(ITableItemProvider)) *out = static_cast<ITableItemProvider *>(this);
        else if (iid == __uuidof(IGridProvider)) *out = static_cast<IGridProvider *>(this);
        else if (iid == __uuidof(IGridItemProvider)) *out = static_cast<IGridItemProvider *>(this);
        else return E_NOINTERFACE;
        AddRef();
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE get_ProviderOptions(ProviderOptions *out) override {
        if (!out) return E_POINTER;
        *out = ProviderOptions_ServerSideProvider;
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE GetPatternProvider(PATTERNID pattern, IUnknown **out) override {
        if (!out) return E_POINTER;
        *out = nullptr;
        Snapshot s(*window, id);
        if (!s.node) return UIA_E_ELEMENTNOTAVAILABLE;
        if (!supports(*s.node, pattern)) return S_OK;
        if (pattern == UIA_TextPatternId || pattern == UIA_TextPattern2Id) return runeCreateTextProvider(this, out);
        if (pattern == UIA_InvokePatternId) *out = static_cast<IInvokeProvider *>(this);
        if (pattern == UIA_TogglePatternId) *out = static_cast<IToggleProvider *>(this);
        if (pattern == UIA_ValuePatternId) *out = static_cast<IValueProvider *>(this);
        if (pattern == UIA_RangeValuePatternId) *out = static_cast<IRangeValueProvider *>(this);
        if (pattern == UIA_ExpandCollapsePatternId) *out = static_cast<IExpandCollapseProvider *>(this);
        if (pattern == UIA_SelectionPatternId) *out = static_cast<ISelectionProvider *>(this);
        if (pattern == UIA_SelectionItemPatternId) *out = static_cast<ISelectionItemProvider *>(this);
        if (pattern == UIA_ScrollPatternId) *out = static_cast<IScrollProvider *>(this);
        if (pattern == UIA_ScrollItemPatternId) *out = static_cast<IScrollItemProvider *>(this);
        if (pattern == UIA_WindowPatternId) *out = static_cast<IWindowProvider *>(this);
        if (pattern == UIA_TablePatternId) *out = static_cast<ITableProvider *>(this);
        if (pattern == UIA_TableItemPatternId) *out = static_cast<ITableItemProvider *>(this);
        if (pattern == UIA_GridPatternId) *out = static_cast<IGridProvider *>(this);
        if (pattern == UIA_GridItemPatternId) *out = static_cast<IGridItemProvider *>(this);
        AddRef();
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE GetPropertyValue(PROPERTYID property, VARIANT *out) override {
        if (!out) return E_POINTER;
        VariantInit(out);
        Snapshot s(*window, id);
        if (!s.node) return UIA_E_ELEMENTNOTAVAILABLE;
        const Node &n = *s.node;
        switch (property) {
        case UIA_IsScrollPatternAvailablePropertyId: return boolProperty(out, n.scrollMetrics().available());
        case UIA_ScrollHorizontallyScrollablePropertyId: return boolProperty(out, n.scrollMetrics().x.active());
        case UIA_ScrollVerticallyScrollablePropertyId: return boolProperty(out, n.scrollMetrics().y.active());
        case UIA_ScrollHorizontalScrollPercentPropertyId: return doubleProperty(out, n.scrollMetrics().x.percent());
        case UIA_ScrollVerticalScrollPercentPropertyId: return doubleProperty(out, n.scrollMetrics().y.percent());
        case UIA_ScrollHorizontalViewSizePropertyId: return doubleProperty(out, n.scrollMetrics().x.size());
        case UIA_ScrollVerticalViewSizePropertyId: return doubleProperty(out, n.scrollMetrics().y.size());
        case UIA_ControlTypePropertyId: return intProperty(out, n.control);
        case UIA_IsDialogPropertyId: return boolProperty(out, n.isDialog());
        case UIA_WindowIsModalPropertyId: return n.isDialog() ? boolProperty(out, n.modal) : S_OK;
        case UIA_SelectionItemIsSelectedPropertyId: return n.supportsSelectionItem() ? boolProperty(out, n.isSelected()) : S_OK;
        case UIA_SelectionIsSelectionRequiredPropertyId:
        case UIA_SelectionCanSelectMultiplePropertyId: return n.isSelector() ? boolProperty(out, false) : S_OK;
        case UIA_OrientationPropertyId: return intProperty(out, n.role == L"tablist" ? OrientationType_Horizontal :
            n.role == L"listbox" ? OrientationType_Vertical : OrientationType_None);
        case UIA_NamePropertyId: return stringProperty(out, n.name);
        case UIA_AutomationIdPropertyId: return stringProperty(out, n.key);
        case UIA_HelpTextPropertyId: return stringProperty(out, n.help);
        case UIA_AriaRolePropertyId:
            if (n.role == L"scroll-view") return stringProperty(out, L"region");
            if (n.role == L"menu-item-radio") return stringProperty(out, L"menuitemradio");
            if (n.role == L"menu-item-check-box") return stringProperty(out, L"menuitemcheckbox");
            if (n.role == L"password-input" || n.role == L"multiline-text-input") return stringProperty(out, L"textbox");
            if (n.role == L"icon") return stringProperty(out, L"img");
            if (n.role == L"splitter") return stringProperty(out, L"separator");
            return stringProperty(out, n.role);
        case UIA_AriaPropertiesPropertyId: {
            std::wstring props;
            if (n.selected >= 0) props += n.selected ? L"selected=true;" : L"selected=false;";
            if (n.expanded >= 0) props += n.expanded ? L"expanded=true;" : L"expanded=false;";
            if (n.toggle >= 0) props += n.toggle == 2 ? L"checked=mixed;" : (n.toggle ? L"checked=true;" : L"checked=false;");
            if (!props.empty()) props.pop_back();
            return stringProperty(out, props);
        }
        case UIA_LevelPropertyId: return n.level > 0 ? intProperty(out, n.level) : S_OK;
        case UIA_HeadingLevelPropertyId: return n.headingLevel() ? intProperty(out, n.headingLevel()) : S_OK;
        case UIA_LandmarkTypePropertyId: return n.landmarkType() ? intProperty(out, n.landmarkType()) : S_OK;
        case UIA_LocalizedLandmarkTypePropertyId:
            return *n.customLandmark() ? stringProperty(out, n.customLandmark()) : S_OK;
        case UIA_PositionInSetPropertyId: return n.position > 0 ? intProperty(out, n.position) : S_OK;
        case UIA_SizeOfSetPropertyId: return n.size > 0 ? intProperty(out, n.size) : S_OK;
        case UIA_AcceleratorKeyPropertyId: return stringProperty(out, n.shortcut);
        case UIA_FrameworkIdPropertyId: return stringProperty(out, L"Rune");
        case UIA_IsKeyboardFocusablePropertyId: return boolProperty(out, n.focusable);
        case UIA_HasKeyboardFocusPropertyId: return boolProperty(out, s.tree->focused == id && s.focused);
        case UIA_IsEnabledPropertyId: return boolProperty(out, !n.disabled);
        case UIA_IsPasswordPropertyId: return boolProperty(out, n.secure);
        case UIA_IsOffscreenPropertyId: {
            if (!IsWindowVisible(s.hwnd) || IsIconic(s.hwnd)) return boolProperty(out, true);
            UiaRect bounds{};
            HRESULT hr = get_BoundingRectangle(&bounds);
            if (FAILED(hr)) return hr;
            WindowDpi dpi(s.hwnd);
            RECT screen = {static_cast<LONG>(bounds.left), static_cast<LONG>(bounds.top),
                           static_cast<LONG>(bounds.left + bounds.width), static_cast<LONG>(bounds.top + bounds.height)};
            return boolProperty(out, bounds.width <= 0 || bounds.height <= 0 ||
                                !MonitorFromRect(&screen, MONITOR_DEFAULTTONULL));
        }
        case UIA_IsContentElementPropertyId:
        case UIA_IsControlElementPropertyId: return boolProperty(out, true);
        case UIA_LiveSettingPropertyId: return intProperty(out, n.live);
        case UIA_IsGridPatternAvailablePropertyId:
        case UIA_IsTablePatternAvailablePropertyId: return boolProperty(out, n.isTable());
        case UIA_IsGridItemPatternAvailablePropertyId:
        case UIA_IsTableItemPatternAvailablePropertyId: return boolProperty(out, n.supportsGridItem());
        case UIA_TableRowOrColumnMajorPropertyId: return n.isTable() ? intProperty(out, RowOrColumnMajor_RowMajor) : S_OK;
        case UIA_GridRowCountPropertyId: return n.isTable() ? intProperty(out, n.rowCount) : S_OK;
        case UIA_GridColumnCountPropertyId: return n.isTable() ? intProperty(out, n.columnCount) : S_OK;
        case UIA_GridItemRowPropertyId: return n.supportsGridItem() ? intProperty(out, n.effectiveRowIndex) : S_OK;
        case UIA_GridItemColumnPropertyId: return n.supportsGridItem() ? intProperty(out, n.columnIndex) : S_OK;
        case UIA_GridItemRowSpanPropertyId: return n.supportsGridItem() ? intProperty(out, std::max(1, n.rowSpan)) : S_OK;
        case UIA_GridItemColumnSpanPropertyId: return n.supportsGridItem() ? intProperty(out, std::max(1, n.columnSpan)) : S_OK;
        default: return S_OK;
        }
    }
    IRawElementProviderSimple *textOwner() override { return this; }
    const void *textWindow() const override { return window.get(); }
    int textId() const override { return id; }
    HRESULT readText(RuneUiaTextSnapshot &out) override {
        Snapshot s(*window, id);
        if (!s.node) return UIA_E_ELEMENTNOTAVAILABLE;
        if (s.node->secure) return E_ACCESSDENIED;
        if (!s.node->field) return UIA_E_NOTSUPPORTED;
        WindowDpi dpi(s.hwnd);
        POINT origin{};
        if (!ClientToScreen(s.hwnd, &origin)) return UIA_E_ELEMENTNOTAVAILABLE;
        out.content = s.node->field;
        out.anchor = s.node->anchor;
        out.focus = s.node->caret;
        out.focused = id == s.tree->focused && s.focused;
        out.readOnly = s.node->readOnly || !s.node->settable;
        out.selectable = !s.node->disabled && s.node->settable;
        out.viewport = IsWindowVisible(s.hwnd) && !IsIconic(s.hwnd) ? s.node->rect : UiaRect{};
        out.screenX = origin.x; out.screenY = origin.y;
        return S_OK;
    }
    HRESULT selectText(int start, int end, const RuneUiaTextContent &expected) override {
        std::lock_guard<std::mutex> lock(window->lock);
        auto found = window->tree->nodes.find(id);
        if (!window->hwnd || found == window->tree->nodes.end()) return UIA_E_ELEMENTNOTAVAILABLE;
        const auto &n = found->second;
        if (n.secure) return E_ACCESSDENIED;
        if (n.disabled) return UIA_E_ELEMENTNOTENABLED;
        if (!n.field || !n.settable) return UIA_E_NOTSUPPORTED;
        if (n.field.get() != &expected && n.field->text != expected.text) return UIA_E_INVALIDOPERATION;
        Action request{id, 0, L"", 0, start, end, n.field};
        window->actions.push_back(std::move(request));
        if (!rune_request_window_paint(window->hwnd, TRUE)) {
            window->actions.pop_back();
            return UIA_E_ELEMENTNOTAVAILABLE;
        }
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE get_HostRawElementProvider(IRawElementProviderSimple **out) override {
        if (!out) return E_POINTER;
        *out = nullptr;
        Snapshot s(*window, id);
        if (!s.node) return UIA_E_ELEMENTNOTAVAILABLE;
        return id == 0 ? UiaHostProviderFromHwnd(s.hwnd, out) : S_OK;
    }
    HRESULT STDMETHODCALLTYPE Navigate(NavigateDirection dir, IRawElementProviderFragment **out) override {
        if (!out) return E_POINTER;
        *out = nullptr;
        Snapshot s(*window, id);
        if (!s.node) return UIA_E_ELEMENTNOTAVAILABLE;
        int target = -1;
        const Node &n = *s.node;
        if (dir == NavigateDirection_Parent) target = n.parent;
        if (dir == NavigateDirection_FirstChild && !n.children.empty()) target = n.children.front();
        if (dir == NavigateDirection_LastChild && !n.children.empty()) target = n.children.back();
        if ((dir == NavigateDirection_NextSibling || dir == NavigateDirection_PreviousSibling) && n.parent >= 0) {
            const auto &children = s.tree->nodes.at(n.parent).children;
            const auto it = std::find(children.begin(), children.end(), id);
            if (it != children.end()) {
                if (dir == NavigateDirection_NextSibling && it + 1 != children.end()) target = *(it + 1);
                if (dir == NavigateDirection_PreviousSibling && it != children.begin()) target = *(it - 1);
            }
        }
        if (target >= 0) *out = new Provider(window, target);
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE GetRuntimeId(SAFEARRAY **out) override {
        if (!out) return E_POINTER;
        *out = nullptr;
        // UIA also asks for the identity of an item in a removal event after the new tree is published.
        if (id == 0) return S_OK; // The window supplies the root identifier.
        SAFEARRAY *array = SafeArrayCreateVector(VT_I4, 0, 2);
        if (!array) return E_OUTOFMEMORY;
        LONG index = 0, value = UiaAppendRuntimeId;
        HRESULT hr = SafeArrayPutElement(array, &index, &value);
        index = 1; value = id;
        if (SUCCEEDED(hr)) hr = SafeArrayPutElement(array, &index, &value);
        if (FAILED(hr)) { SafeArrayDestroy(array); return hr; }
        *out = array;
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE get_BoundingRectangle(UiaRect *out) override {
        if (!out) return E_POINTER;
        *out = {};
        Snapshot s(*window, id);
        if (!s.node) return UIA_E_ELEMENTNOTAVAILABLE;
        WindowDpi dpi(s.hwnd);
        POINT origin{};
        if (!ClientToScreen(s.hwnd, &origin)) return UIA_E_ELEMENTNOTAVAILABLE;
        *out = s.node->rect;
        if (id == 0) {
            RECT client{};
            if (!GetClientRect(s.hwnd, &client)) return UIA_E_ELEMENTNOTAVAILABLE;
            out->width = client.right; out->height = client.bottom;
        }
        out->left += origin.x;
        out->top += origin.y;
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE GetEmbeddedFragmentRoots(SAFEARRAY **out) override {
        if (!out) return E_POINTER;
        *out = nullptr;
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE get_FragmentRoot(IRawElementProviderFragmentRoot **out) override {
        if (!out) return E_POINTER;
        *out = nullptr;
        Snapshot s(*window, id);
        if (!s.node) return UIA_E_ELEMENTNOTAVAILABLE;
        *out = new Provider(window, 0);
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE ElementProviderFromPoint(double x, double y, IRawElementProviderFragment **out) override {
        if (!out) return E_POINTER;
        *out = nullptr;
        Snapshot s(*window, 0);
        if (!s.node) return UIA_E_ELEMENTNOTAVAILABLE;
        WindowDpi dpi(s.hwnd);
        POINT origin{};
        if (!ClientToScreen(s.hwnd, &origin)) return UIA_E_ELEMENTNOTAVAILABLE;
        RECT client{};
        if (!GetClientRect(s.hwnd, &client)) return UIA_E_ELEMENTNOTAVAILABLE;
        x -= origin.x; y -= origin.y;
        if (x < 0 || x >= client.right || y < 0 || y >= client.bottom) return S_OK;
        *out = new Provider(window, std::max(0, hit(*s.tree, *s.node, x, y)));
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE GetFocus(IRawElementProviderFragment **out) override {
        if (!out) return E_POINTER;
        *out = nullptr;
        Snapshot s(*window, 0);
        if (!s.node) return UIA_E_ELEMENTNOTAVAILABLE;
        if (s.focused) *out = new Provider(window, s.tree->focused);
        return S_OK;
    }
    HRESULT enqueue(int kind, PATTERNID pattern, const wchar_t *text = L"", double number = 0) {
        std::lock_guard<std::mutex> lock(window->lock);
        const auto found = window->tree->nodes.find(id);
        if (!window->hwnd || found == window->tree->nodes.end()) return UIA_E_ELEMENTNOTAVAILABLE;
        const Node &n = found->second;
        if (n.disabled && kind != RUNE_UIA_SCROLL_INTO_VIEW) return UIA_E_ELEMENTNOTENABLED;
        if (pattern && !supports(n, pattern)) return UIA_E_NOTSUPPORTED;
        if (kind == RUNE_UIA_SELECT && n.isSelected() == (number != 0)) return S_OK;
        if (kind == RUNE_UIA_PRESS && !n.pressable) return UIA_E_NOTSUPPORTED;
        if (kind == RUNE_UIA_SHOW_CONTEXT_MENU && !n.contextMenu) return UIA_E_NOTSUPPORTED;
        if (kind == RUNE_UIA_FOCUS && !n.focusable) return UIA_E_NOTSUPPORTED;
        if ((kind == RUNE_UIA_SET_TEXT || kind == RUNE_UIA_SET_NUMBER) && (!n.settable || n.readOnly)) return UIA_E_NOTSUPPORTED;
        window->actions.push_back({id, kind, text, number, 0, 0, nullptr});
        if (!rune_request_window_paint(window->hwnd, TRUE)) {
            window->actions.pop_back();
            return UIA_E_ELEMENTNOTAVAILABLE;
        }
        return S_OK;
    }
#ifdef __IRawElementProviderSimple2_INTERFACE_DEFINED__
    HRESULT STDMETHODCALLTYPE ShowContextMenu() override { return enqueue(RUNE_UIA_SHOW_CONTEXT_MENU, 0); }
#endif
    HRESULT STDMETHODCALLTYPE SetFocus() override { return enqueue(RUNE_UIA_FOCUS, 0); }
    static bool steps(ScrollAmount amount, int8_t &value) {
        switch (amount) {
        case ScrollAmount_NoAmount: value = 0; break;
        case ScrollAmount_LargeDecrement: value = -2; break;
        case ScrollAmount_SmallDecrement: value = -1; break;
        case ScrollAmount_SmallIncrement: value = 1; break;
        case ScrollAmount_LargeIncrement: value = 2; break;
        default: return false;
        }
        return true;
    }

    // All axes of one COM call are validated on a single tree and enqueued
    // together. Producers cannot interleave the two halves of a movement.
    HRESULT enqueueScroll(RuneUiaScrollRequest request, double xPercent, double yPercent) {
        std::lock_guard<std::mutex> lock(window->lock);
        const auto found = window->tree->nodes.find(id);
        if (!window->hwnd || found == window->tree->nodes.end()) return UIA_E_ELEMENTNOTAVAILABLE;
        const Node &n = found->second;
        if (n.disabled) return UIA_E_ELEMENTNOTENABLED;
        const auto &metrics = n.scrollMetrics();
        if (!metrics.x.accepts(request.x_steps) || !metrics.y.accepts(request.y_steps)) return UIA_E_INVALIDOPERATION;
        if (xPercent != -1) {
            if (!metrics.x.active() || !metrics.x.axis.settable) return UIA_E_INVALIDOPERATION;
            request.set_x = 1;
            request.x = metrics.x.offsetForPercent(xPercent);
        }
        if (yPercent != -1) {
            if (!metrics.y.active() || !metrics.y.axis.settable) return UIA_E_INVALIDOPERATION;
            request.set_y = 1;
            request.y = metrics.y.offsetForPercent(yPercent);
        }
        if (!request.x_steps && !request.y_steps && !request.set_x && !request.set_y) return S_OK;
        request.id = id;
        Action queued{};
        queued.id = id;
        queued.scroll = request;
        window->actions.push_back(std::move(queued));
        if (!rune_request_window_paint(window->hwnd, TRUE)) {
            window->actions.pop_back();
            return UIA_E_ELEMENTNOTAVAILABLE;
        }
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE Scroll(ScrollAmount horizontal, ScrollAmount vertical) override {
        RuneUiaScrollRequest request{};
        if (!steps(horizontal, request.x_steps) || !steps(vertical, request.y_steps)) return E_INVALIDARG;
        return enqueueScroll(request, -1, -1);
    }
    HRESULT STDMETHODCALLTYPE SetScrollPercent(double x, double y) override {
        if (!RuneScrollAxis::validPercent(x) || !RuneScrollAxis::validPercent(y)) return E_INVALIDARG;
        return enqueueScroll({}, x, y);
    }
    template <typename T, typename Get>
    HRESULT readScroll(T *out, Get get) {
        if (!out) return E_POINTER;
        Snapshot snapshot(*window, id);
        if (!snapshot.node) return UIA_E_ELEMENTNOTAVAILABLE;
        *out = get(snapshot.node->scrollMetrics());
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE get_HorizontalScrollPercent(double *out) override {
        return readScroll(out, [](const RuneScrollMetrics &s) { return s.x.percent(); });
    }
    HRESULT STDMETHODCALLTYPE get_VerticalScrollPercent(double *out) override {
        return readScroll(out, [](const RuneScrollMetrics &s) { return s.y.percent(); });
    }
    HRESULT STDMETHODCALLTYPE get_HorizontalViewSize(double *out) override {
        return readScroll(out, [](const RuneScrollMetrics &s) { return s.x.size(); });
    }
    HRESULT STDMETHODCALLTYPE get_VerticalViewSize(double *out) override {
        return readScroll(out, [](const RuneScrollMetrics &s) { return s.y.size(); });
    }
    HRESULT STDMETHODCALLTYPE get_HorizontallyScrollable(BOOL *out) override {
        return readScroll(out, [](const RuneScrollMetrics &s) { return s.x.active(); });
    }
    HRESULT STDMETHODCALLTYPE get_VerticallyScrollable(BOOL *out) override {
        return readScroll(out, [](const RuneScrollMetrics &s) { return s.y.active(); });
    }
    HRESULT STDMETHODCALLTYPE ScrollIntoView() override { return enqueue(RUNE_UIA_SCROLL_INTO_VIEW, UIA_ScrollItemPatternId); }
    HRESULT scrollTextIntoView() override { return enqueue(RUNE_UIA_SCROLL_INTO_VIEW, UIA_TextPatternId); }
    HRESULT STDMETHODCALLTYPE Invoke() override { return enqueue(RUNE_UIA_PRESS, UIA_InvokePatternId); }
    HRESULT STDMETHODCALLTYPE Toggle() override { return enqueue(RUNE_UIA_PRESS, UIA_TogglePatternId); }
    HRESULT expanded(bool desired) {
        Snapshot s(*window, id);
        if (!s.node) return UIA_E_ELEMENTNOTAVAILABLE;
        if (!supports(*s.node, UIA_ExpandCollapsePatternId)) return UIA_E_NOTSUPPORTED;
        if (s.node->disabled) return UIA_E_ELEMENTNOTENABLED;
        if (s.node->expanded == desired) return S_OK;
        return enqueue(desired ? RUNE_UIA_EXPAND : RUNE_UIA_COLLAPSE, UIA_ExpandCollapsePatternId);
    }
    HRESULT STDMETHODCALLTYPE Expand() override { return expanded(true); }
    HRESULT STDMETHODCALLTYPE Collapse() override { return expanded(false); }
    HRESULT STDMETHODCALLTYPE get_ExpandCollapseState(ExpandCollapseState *out) override {
        if (!out) return E_POINTER;
        Snapshot s(*window, id);
        if (!s.node) return UIA_E_ELEMENTNOTAVAILABLE;
        if (s.node->expanded < 0) return UIA_E_NOTSUPPORTED;
        *out = s.node->expanded ? ExpandCollapseState_Expanded : ExpandCollapseState_Collapsed;
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE GetSelection(SAFEARRAY **out) override {
        if (!out) return E_POINTER;
        *out = nullptr;
        Snapshot s(*window, id);
        if (!s.node) return UIA_E_ELEMENTNOTAVAILABLE;
        if (!supports(*s.node, UIA_SelectionPatternId)) return UIA_E_NOTSUPPORTED;
        std::vector<int> selected;
        std::vector<int> pending(s.node->children.rbegin(), s.node->children.rend());
        while (!pending.empty()) {
            const Node &item = s.tree->nodes.at(pending.back());
            pending.pop_back();
            if (item.isItemLike()) {
                if (item.selected == 1) selected.push_back(item.id);
            } else {
                pending.insert(pending.end(), item.children.rbegin(), item.children.rend());
            }
        }
        return providerArray(selected, out);
    }
    HRESULT providerArray(const std::vector<int> &ids, SAFEARRAY **out) {
        SAFEARRAY *items = SafeArrayCreateVector(VT_UNKNOWN, 0, static_cast<ULONG>(ids.size()));
        if (!items) return E_OUTOFMEMORY;
        for (LONG i = 0; i < static_cast<LONG>(ids.size()); ++i) {
            IRawElementProviderSimple *item = new Provider(window, ids[i]);
            HRESULT hr = SafeArrayPutElement(items, &i, item);
            item->Release();
            if (FAILED(hr)) { SafeArrayDestroy(items); return hr; }
        }
        *out = items;
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE get_CanSelectMultiple(BOOL *out) override {
        if (!out) return E_POINTER;
        Snapshot s(*window, id);
        if (!s.node) return UIA_E_ELEMENTNOTAVAILABLE;
        *out = FALSE;
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE get_IsSelectionRequired(BOOL *out) override {
        // Rune does not set either AccessKit container flag.
        return get_CanSelectMultiple(out);
    }
    HRESULT STDMETHODCALLTYPE get_IsSelected(BOOL *out) override {
        if (!out) return E_POINTER;
        Snapshot s(*window, id);
        if (!s.node) return UIA_E_ELEMENTNOTAVAILABLE;
        *out = s.node->isSelected();
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE get_SelectionContainer(IRawElementProviderSimple **out) override {
        if (!out) return E_POINTER;
        *out = nullptr;
        Snapshot s(*window, id);
        if (!s.node) return UIA_E_ELEMENTNOTAVAILABLE;
        if (s.node->selectionContainer < 0) return E_FAIL;
        *out = new Provider(window, s.node->selectionContainer);
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE Select() override { return enqueue(RUNE_UIA_SELECT, UIA_SelectionItemPatternId, L"", 1); }
    HRESULT STDMETHODCALLTYPE AddToSelection() override { return Select(); }
    HRESULT STDMETHODCALLTYPE RemoveFromSelection() override { return enqueue(RUNE_UIA_SELECT, UIA_SelectionItemPatternId); }
    HRESULT STDMETHODCALLTYPE get_ToggleState(ToggleState *out) override {
        if (!out) return E_POINTER;
        Snapshot s(*window, id); if (!s.node) return UIA_E_ELEMENTNOTAVAILABLE;
        if (s.node->toggle < 0) return UIA_E_NOTSUPPORTED;
        *out = static_cast<ToggleState>(s.node->toggle); return S_OK;
    }
    HRESULT STDMETHODCALLTYPE SetValue(LPCWSTR value) override {
        return value ? enqueue(RUNE_UIA_SET_TEXT, UIA_ValuePatternId, value) : E_INVALIDARG;
    }
    HRESULT STDMETHODCALLTYPE SetValue(double value) override { return enqueue(RUNE_UIA_SET_NUMBER, UIA_RangeValuePatternId, L"", value); }
    HRESULT STDMETHODCALLTYPE get_Value(BSTR *out) override {
        if (!out) return E_POINTER;
        *out = nullptr;
        Snapshot s(*window, id); if (!s.node) return UIA_E_ELEMENTNOTAVAILABLE;
        if (!supports(*s.node, UIA_ValuePatternId)) return UIA_E_NOTSUPPORTED;
        if (s.node->secure) return E_ACCESSDENIED;
        *out = SysAllocStringLen(s.node->valueText().data(), static_cast<UINT>(s.node->valueText().size()));
        return *out ? S_OK : E_OUTOFMEMORY;
    }
    HRESULT STDMETHODCALLTYPE get_IsReadOnly(BOOL *out) override {
        if (!out) return E_POINTER;
        Snapshot s(*window, id); if (!s.node) return UIA_E_ELEMENTNOTAVAILABLE;
        *out = !s.node->settable || s.node->readOnly;
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE get_IsModal(BOOL *out) override {
        if (!out) return E_POINTER;
        Snapshot s(*window, id);
        if (!s.node) return UIA_E_ELEMENTNOTAVAILABLE;
        if (!s.node->isDialog()) return UIA_E_NOTSUPPORTED;
        *out = s.node->modal;
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE get_WindowInteractionState(WindowInteractionState *out) override {
        if (!out) return E_POINTER;
        *out = WindowInteractionState_ReadyForUserInteraction;
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE SetVisualState(WindowVisualState) override { return UIA_E_INVALIDOPERATION; }
    HRESULT STDMETHODCALLTYPE Close() override { return UIA_E_NOTSUPPORTED; }
    HRESULT STDMETHODCALLTYPE WaitForInputIdle(int, BOOL *) override { return UIA_E_NOTSUPPORTED; }
    HRESULT STDMETHODCALLTYPE get_CanMaximize(BOOL *) override { return UIA_E_NOTSUPPORTED; }
    HRESULT STDMETHODCALLTYPE get_CanMinimize(BOOL *) override { return UIA_E_NOTSUPPORTED; }
    HRESULT STDMETHODCALLTYPE get_IsTopmost(BOOL *) override { return UIA_E_NOTSUPPORTED; }
    HRESULT STDMETHODCALLTYPE get_WindowVisualState(WindowVisualState *) override { return UIA_E_NOTSUPPORTED; }
    HRESULT range(double *out, double Node::*member) {
        if (!out) return E_POINTER;
        Snapshot s(*window, id); if (!s.node) return UIA_E_ELEMENTNOTAVAILABLE;
        if (!s.node->hasRange) return UIA_E_NOTSUPPORTED;
        *out = s.node->*member;
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE get_Value(double *out) override { return range(out, &Node::number); }
    HRESULT STDMETHODCALLTYPE get_Minimum(double *out) override { return range(out, &Node::minimum); }
    HRESULT STDMETHODCALLTYPE get_Maximum(double *out) override { return range(out, &Node::maximum); }
    HRESULT STDMETHODCALLTYPE get_SmallChange(double *out) override { return range(out, &Node::step); }
    HRESULT STDMETHODCALLTYPE get_LargeChange(double *out) override { return range(out, &Node::step); }
    // A header describes all overlapping spans. Inside a header tier only
    // earlier tiers describe it, and each cell or nested table ends the walk.
    enum class HeaderAxis { row, column };
    static bool describes(const Node &header, const Node &cell, HeaderAxis axis) {
        if (header.id == cell.id) return false;
        const bool row = axis == HeaderAxis::row;
        if (header.role == cell.role &&
            (row ? header.columnIndex >= cell.columnIndex : header.effectiveRowIndex >= cell.effectiveRowIndex))
            return false;
        const int a = row ? header.effectiveRowIndex : header.columnIndex;
        const int b = row ? cell.effectiveRowIndex : cell.columnIndex;
        const int aSpan = row ? header.rowSpan : header.columnSpan;
        const int bSpan = row ? cell.rowSpan : cell.columnSpan;
        // Avoid overflowing near the maximum column or row number.
        return a >= 0 && (a <= b ? b - a < aSpan : a - b < bSpan);
    }
    HRESULT headers(SAFEARRAY **out, HeaderAxis axis, bool forItem) {
        if (!out) return E_POINTER;
        *out = nullptr;
        Snapshot s(*window, id);
        if (!s.node) return UIA_E_ELEMENTNOTAVAILABLE;
        if (forItem ? !s.node->supportsGridItem() : !s.node->isTable()) return UIA_E_NOTSUPPORTED;
        const Node &grid = forItem ? s.tree->nodes.at(s.node->containingGrid) : *s.node;
        const auto role = axis == HeaderAxis::row ? L"rowheader" : L"columnheader";
        std::vector<int> ids;
        std::vector<int> pending(grid.children.rbegin(), grid.children.rend());
        while (!pending.empty()) {
            const Node &child = s.tree->nodes.at(pending.back());
            pending.pop_back();
            if (child.role == role && (!forItem || describes(child, *s.node, axis))) ids.push_back(child.id);
            if (!child.isTableCellRole() && !child.isTableRole())
                pending.insert(pending.end(), child.children.rbegin(), child.children.rend());
        }
        return providerArray(ids, out);
    }
    HRESULT STDMETHODCALLTYPE GetRowHeaders(SAFEARRAY **out) override {
        return headers(out, HeaderAxis::row, false);
    }
    HRESULT STDMETHODCALLTYPE GetColumnHeaders(SAFEARRAY **out) override {
        return headers(out, HeaderAxis::column, false);
    }
    HRESULT STDMETHODCALLTYPE GetRowHeaderItems(SAFEARRAY **out) override {
        return headers(out, HeaderAxis::row, true);
    }
    HRESULT STDMETHODCALLTYPE GetColumnHeaderItems(SAFEARRAY **out) override {
        return headers(out, HeaderAxis::column, true);
    }
    HRESULT STDMETHODCALLTYPE get_RowOrColumnMajor(RowOrColumnMajor *out) override {
        if (!out) return E_POINTER;
        Snapshot s(*window, id);
        if (!s.node) return UIA_E_ELEMENTNOTAVAILABLE;
        if (!s.node->isTable()) return UIA_E_NOTSUPPORTED;
        *out = RowOrColumnMajor_RowMajor;
        return S_OK;
    }
    // UIA IGridProvider & IGridItemProvider (#2988)
    HRESULT STDMETHODCALLTYPE GetItem(int row, int column, IRawElementProviderSimple **out) override {
        if (!out) return E_POINTER;
        *out = nullptr;
        if (row < 0 || column < 0) return E_INVALIDARG;
        Snapshot s(*window, id);
        if (!s.node) return UIA_E_ELEMENTNOTAVAILABLE;
        if (!s.node->isTable()) return UIA_E_NOTSUPPORTED;
        const int cellId = findGridItem(*s.tree, *s.node, row, column);
        if (cellId < 0) return E_INVALIDARG;
        *out = new Provider(window, cellId);
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE get_RowCount(int *out) override {
        if (!out) return E_POINTER;
        Snapshot s(*window, id);
        if (!s.node) return UIA_E_ELEMENTNOTAVAILABLE;
        if (!s.node->isTable()) return UIA_E_NOTSUPPORTED;
        *out = s.node->rowCount;
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE get_ColumnCount(int *out) override {
        if (!out) return E_POINTER;
        Snapshot s(*window, id);
        if (!s.node) return UIA_E_ELEMENTNOTAVAILABLE;
        if (!s.node->isTable()) return UIA_E_NOTSUPPORTED;
        *out = s.node->columnCount;
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE get_Row(int *out) override {
        if (!out) return E_POINTER;
        Snapshot s(*window, id);
        if (!s.node) return UIA_E_ELEMENTNOTAVAILABLE;
        if (!s.node->supportsGridItem()) return UIA_E_NOTSUPPORTED;
        *out = s.node->effectiveRowIndex;
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE get_Column(int *out) override {
        if (!out) return E_POINTER;
        Snapshot s(*window, id);
        if (!s.node) return UIA_E_ELEMENTNOTAVAILABLE;
        if (!s.node->supportsGridItem()) return UIA_E_NOTSUPPORTED;
        *out = s.node->columnIndex;
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE get_RowSpan(int *out) override {
        if (!out) return E_POINTER;
        Snapshot s(*window, id);
        if (!s.node) return UIA_E_ELEMENTNOTAVAILABLE;
        if (!s.node->supportsGridItem()) return UIA_E_NOTSUPPORTED;
        *out = std::max(1, s.node->rowSpan);
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE get_ColumnSpan(int *out) override {
        if (!out) return E_POINTER;
        Snapshot s(*window, id);
        if (!s.node) return UIA_E_ELEMENTNOTAVAILABLE;
        if (!s.node->supportsGridItem()) return UIA_E_NOTSUPPORTED;
        *out = std::max(1, s.node->columnSpan);
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE get_ContainingGrid(IRawElementProviderSimple **out) override {
        if (!out) return E_POINTER;
        *out = nullptr;
        Snapshot s(*window, id);
        if (!s.node) return UIA_E_ELEMENTNOTAVAILABLE;
        if (!s.node->supportsGridItem()) return E_FAIL;
        *out = new Provider(window, s.node->containingGrid);
        return S_OK;
    }
};
} // namespace

struct RuneUiaHost {
    std::shared_ptr<Window> window;
    std::shared_ptr<Tree> staging;
    std::shared_ptr<const Tree> beforeActivation;
    Provider *root;
    HWND attached; // Owned by the window thread until WM_NCDESTROY or explicit detach.
    bool initializedCOM;
    bool published = false;
    void *activationContext = nullptr;
    void (*activate)(void *) = nullptr;
    bool answeringDemand = false;
    uint64_t requestGeneration = 0;
    ULONGLONG lastRequest = 0;
    explicit RuneUiaHost(HWND hwnd) : window(std::make_shared<Window>(hwnd)), root(new Provider(window, 0)), attached(hwnd),
        initializedCOM(SUCCEEDED(CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED))) {}
    ~RuneUiaHost() {
        root->Release();
        if (initializedCOM) CoUninitialize();
    }
};

namespace {
const UINT_PTR subclassID = 0x52554158;
void raiseProperty(Provider *, PROPERTYID, VARIANT, VARIANT);

void raiseFocus(const std::shared_ptr<Window> &window, int id, bool hostChanged) {
    Snapshot s(*window, id);
    if (!s.node || s.tree->focused != id || (!s.focused && !hostChanged)) return;
    Provider *p = new Provider(window, id);
    if (s.focused) {
        UiaRaiseAutomationEvent(p, UIA_AutomationFocusChangedEventId);
    } else {
        VARIANT a{}, b{};
        boolProperty(&a, true);
        boolProperty(&b, false);
        raiseProperty(p, UIA_HasKeyboardFocusPropertyId, a, b);
    }
    p->Release();
}

// The adapter lock protects only snapshot updates. Raising a UIA event
// may synchronously re-enter this subclass, including on a focus loss.
void updateHostFocus(RuneUiaHost *host, bool focused) {
    const auto window = host->window;
    int id;
    {
        std::lock_guard<std::mutex> lock(window->lock);
        if (!window->hwnd || window->focused == focused) return;
        window->focused = focused;
        if (!window->active || !host->published || host->answeringDemand || host->beforeActivation) return;
        id = window->tree->focused;
    }
    if (UiaClientsAreListening()) raiseFocus(window, id, true);
}

LRESULT CALLBACK accessibilityProc(HWND hwnd, UINT msg, WPARAM w, LPARAM l, UINT_PTR, DWORD_PTR data) {
    auto *host = reinterpret_cast<RuneUiaHost *>(data);
    if (msg == WM_GETOBJECT) {
        // Senders may either sign-extend or zero-extend the 32-bit MSAA object ID.
        const int32_t object = static_cast<int32_t>(l);
        if (object < 0 && object != UiaRootObjectId && object != OBJID_CLIENT)
            return DefSubclassProc(hwnd, msg, w, l);
        const ULONGLONG now = GetTickCount64();
        const bool renew = now - host->lastRequest >= 10000;
        host->lastRequest = now;
        ++host->requestGeneration;
        bool first;
        {
            std::lock_guard<std::mutex> lock(host->window->lock);
            if (!host->window->hwnd) return 0;
            first = !host->window->active;
            host->window->active = true;
        }
        if (host->activate && (first || !host->published) && !host->answeringDemand) {
            host->answeringDemand = true;
            host->activate(host->activationContext);
            host->answeringDemand = false;
        }
        if (first || renew) {
            // Complete deferred layout and deliver activation events after responding to UIA.
            rune_request_window_paint(hwnd, TRUE);
        }
        // UI Automation may send another WM_GETOBJECT during this call.
        return UiaReturnRawElementProvider(hwnd, w, l, host->root);
    }
    switch (msg) {
    case WM_SETFOCUS: updateHostFocus(host, nativeFocus(hwnd)); break;
    case WM_KILLFOCUS: updateHostFocus(host, false); break;
    case WM_ACTIVATEAPP: updateHostFocus(host, w && nativeFocus(hwnd)); break;
    case WM_ACTIVATE:
        updateHostFocus(host, LOWORD(w) != WA_INACTIVE && !HIWORD(w) && nativeFocus(hwnd));
        break;
    }
    if (msg == WM_DESTROY) {
        bool active;
        host->window->disconnected.store(true, std::memory_order_release);
        {
            std::lock_guard<std::mutex> lock(host->window->lock);
            active = host->window->active;
            host->window->hwnd = nullptr;
        }
        // Release UIA's map of providers that raised events while this HWND was alive (#2959).
        if (active && IsWindow(hwnd)) UiaReturnRawElementProvider(hwnd, 0, 0, nullptr);
    }
    if (msg == WM_NCDESTROY) {
        host->attached = nullptr;
        RemoveWindowSubclass(hwnd, accessibilityProc, subclassID);
    }
    return DefSubclassProc(hwnd, msg, w, l);
}
void raiseProperty(Provider *provider, PROPERTYID id, VARIANT before, VARIANT after) {
    UiaRaiseAutomationPropertyChangedEvent(provider, id, before, after);
    VariantClear(&before);
    VariantClear(&after);
}
struct SelectionChanges {
    std::vector<int> added, removed;
};
using SelectionChangesByContainer = std::unordered_map<int, SelectionChanges>;

void raiseSelectionChanges(const std::shared_ptr<Window> &window, const Tree &after,
                           const SelectionChangesByContainer &changes) {
    auto raiseItem = [&](int id, bool selected, EVENTID event) {
        Provider *item = new Provider(window, id);
        if (event) UiaRaiseAutomationEvent(item, event);
        VARIANT before{}, now{};
        boolProperty(&before, !selected); boolProperty(&now, selected);
        raiseProperty(item, UIA_SelectionItemIsSelectedPropertyId, before, now);
        item->Release();
    };
    for (const auto &group : changes) {
        const auto found = after.nodes.find(group.first);
        if (found == after.nodes.end()) continue;
        const Node &node = found->second;
        const auto &items = group.second;
        if (node.isSelector()) {
            // AccessKit coalesces by the raw selected state of direct, exposed children.
            // Checked radios have a SelectionItem state, but no raw selected state.
            int onlySelected = -1;
            for (const int child : node.children) {
                if (after.nodes.at(child).selected != 1) continue;
                if (onlySelected >= 0) { onlySelected = -1; break; }
                onlySelected = child;
            }
            if (onlySelected >= 0) {
                raiseItem(onlySelected, true, UIA_SelectionItem_ElementSelectedEventId);
                for (const int removed : items.removed) raiseItem(removed, false, 0);
                continue;
            }
            if (items.added.size() + items.removed.size() > 20) {
                Provider *container = new Provider(window, node.id);
                UiaRaiseAutomationEvent(container, UIA_Selection_InvalidatedEventId);
                container->Release();
                continue;
            }
        }
        // Rune does not set AccessKit's multiselectable flag on its containers.
        for (const int added : items.added) raiseItem(added, true, UIA_SelectionItem_ElementSelectedEventId);
        for (const int removed : items.removed) raiseItem(removed, false, UIA_SelectionItem_ElementRemovedFromSelectionEventId);
    }
}

// UIA notifications arrived in Windows 10 version 1709. Keep the legacy
// LiveRegionChanged event for earlier systems and unimplemented adapters.
using RaiseNotification = HRESULT (WINAPI *)(IRawElementProviderSimple *, NotificationKind,
                                              NotificationProcessing, BSTR, BSTR);
RaiseNotification resolveNotification() {
    static const auto proc = []() -> RaiseNotification {
        HMODULE module = GetModuleHandleW(L"UIAutomationCore.dll");
        if (!module) return nullptr;
        return reinterpret_cast<RaiseNotification>(GetProcAddress(module, "UiaRaiseNotificationEvent"));
    }();
    return proc;
}

bool notificationPadding(wchar_t ch) {
    // Unicode White_Space plus the zero-width space used to repeat announcements.
    return (ch >= 9 && ch <= 13) || ch == 0x20 || ch == 0x85 || ch == 0xa0 || ch == 0x1680 ||
           (ch >= 0x2000 && ch <= 0x200b) || ch == 0x2028 || ch == 0x2029 || ch == 0x202f ||
           ch == 0x205f || ch == 0x3000;
}

void announceLive(Provider *provider, const Node &node, RaiseNotification raise) {
    if (!node.live || node.secure) return;
    const auto &name = node.name;
    size_t begin = 0, end = name.size();
    while (begin < end && notificationPadding(name[begin])) ++begin;
    while (end > begin && notificationPadding(name[end - 1])) --end;
    if (begin == end) return;
    if (raise) {
        wchar_t key[64];
        std::swprintf(key, 64, L"accesskit.live.%032x", static_cast<unsigned>(node.id));
        BSTR activity = SysAllocString(key);
        BSTR display = SysAllocStringLen(name.data() + begin, static_cast<UINT>(end - begin));
        const auto processing = node.live == 2 ? NotificationProcessing_ImportantMostRecent : NotificationProcessing_All;
        const HRESULT result = activity && display
            ? raise(provider, NotificationKind_Other, processing, display, activity)
            : E_OUTOFMEMORY;
        SysFreeString(display);
        SysFreeString(activity);
        if (result != E_NOTIMPL) return;
    }
    UiaRaiseAutomationEvent(provider, UIA_LiveRegionChangedEventId);
}

uint32_t raiseChanges(const std::shared_ptr<Window> &window, const Tree &before, const Tree &after, bool focusChanged, bool uiaListening) {
    bool structureChanged = before.nodes.size() != after.nodes.size();
    bool moved = false;
    size_t addedNodes = 0;
    SelectionChangesByContainer selections;
    auto recordSelection = [&](const Node &item, bool selected) {
        auto &changes = selections[item.selectionContainer >= 0 ? item.selectionContainer : item.id];
        (selected ? changes.added : changes.removed).push_back(item.id);
    };
    for (const auto &pair : after.nodes) {
        const auto prior = before.nodes.find(pair.first);
        if (prior == before.nodes.end()) {
            structureChanged = true;
            ++addedNodes;
            if (uiaListening && pair.second.live && !pair.second.name.empty()) {
                Provider *provider = new Provider(window, pair.first);
                announceLive(provider, pair.second, resolveNotification());
                provider->Release();
            }
            if (uiaListening && pair.second.supportsSelectionItem() && pair.second.isSelected())
                recordSelection(pair.second, true);
            continue;
        }
        const Node &old = prior->second, &node = pair.second;
        const bool changedRole = node.role != old.role;
        if (node.children != old.children || changedRole ||
            node.selectionContainer != old.selectionContainer || node.pressable != old.pressable ||
            node.contextMenu != old.contextMenu ||
            node.hasRange != old.hasRange || node.scrollItem != old.scrollItem ||
            (node.expanded >= 0) != (old.expanded >= 0)) structureChanged = true;
        if (old.rect.left != node.rect.left || old.rect.top != node.rect.top ||
            old.rect.width != node.rect.width || old.rect.height != node.rect.height) moved = true;
        if (!uiaListening) continue;
        const bool changedScroll = (old.scroll || node.scroll) && node.scrollMetrics().differs(old.scrollMetrics());
        const bool changedSpelling = old.field && node.field && old.field->spelling != node.field->spelling;
        const bool changedDialog = changedRole && old.isDialog() != node.isDialog();
        const bool changedModal = old.modal != node.modal && old.isDialog() && node.isDialog();
        const bool changedName = old.name != node.name;
        const bool changedLive = old.live != node.live;
        const bool changedHeading = (changedRole || old.level != node.level) && old.headingLevel() != node.headingLevel();
        const bool landmarkMayChange = changedRole || old.name.empty() != node.name.empty();
        const bool changedLandmark = landmarkMayChange && old.landmarkType() != node.landmarkType();
        const bool changedLandmarkName = landmarkMayChange && wcscmp(old.customLandmark(), node.customLandmark()) != 0;
        const bool changedValue = !node.secure && node.valueText() != old.valueText();
        const bool changedTextSelection = node.field && (old.anchor != node.anchor || old.caret != node.caret);
        const bool changedProtection = old.secure != node.secure;
        const bool changedTextPattern = bool(old.field) != bool(node.field);
        const bool changedRange = node.hasRange && old.number != node.number;
        const bool changedToggle = node.toggle != old.toggle && supports(old, UIA_TogglePatternId) && supports(node, UIA_TogglePatternId);
        if ((changedRole || old.selected != node.selected || old.toggle != node.toggle) &&
            node.supportsSelectionItem() && old.isSelected() != node.isSelected()) {
            recordSelection(node, node.isSelected());
        }
        const bool changedExpansion = node.expanded >= 0 && old.expanded != node.expanded;
        const bool changedEnabled = node.disabled != old.disabled;
        const bool changedGrid = old.isTable() != node.isTable() ||
            (node.isTable() && (old.rowCount != node.rowCount || old.columnCount != node.columnCount));
        const bool changedGridItem = old.supportsGridItem() != node.supportsGridItem() ||
            (node.supportsGridItem() && (old.effectiveRowIndex != node.effectiveRowIndex ||
                                         old.columnIndex != node.columnIndex ||
                                         old.rowSpan != node.rowSpan ||
                                         old.columnSpan != node.columnSpan));
        if (!(changedName || changedValue || changedRange || changedToggle || changedExpansion ||
              changedEnabled || changedTextSelection || changedProtection || changedTextPattern ||
              changedHeading || changedLandmark || changedLandmarkName || changedDialog || changedModal ||
              changedGrid || changedGridItem || changedScroll || changedSpelling || changedLive)) continue;
        Provider *p = new Provider(window, node.id);
        if (changedSpelling && !changedValue)
            UiaRaiseAutomationEvent(p, UIA_Text_TextChangedEventId);
        if (changedScroll) {
            const auto &before = old.scrollMetrics(), &after = node.scrollMetrics();
            auto boolean = [&](PROPERTYID property, bool previous, bool current) {
                if (previous == current) return;
                VARIANT a{}, b{};
                boolProperty(&a, previous); boolProperty(&b, current);
                raiseProperty(p, property, a, b);
            };
            auto number = [&](PROPERTYID property, double previous, double current) {
                if (previous == current) return;
                VARIANT a{}, b{};
                doubleProperty(&a, previous); doubleProperty(&b, current);
                raiseProperty(p, property, a, b);
            };
            boolean(UIA_IsScrollPatternAvailablePropertyId, before.available(), after.available());
            boolean(UIA_ScrollHorizontallyScrollablePropertyId, before.x.active(), after.x.active());
            boolean(UIA_ScrollVerticallyScrollablePropertyId, before.y.active(), after.y.active());
            number(UIA_ScrollHorizontalScrollPercentPropertyId, before.x.percent(), after.x.percent());
            number(UIA_ScrollVerticalScrollPercentPropertyId, before.y.percent(), after.y.percent());
            number(UIA_ScrollHorizontalViewSizePropertyId, before.x.size(), after.x.size());
            number(UIA_ScrollVerticalViewSizePropertyId, before.y.size(), after.y.size());
        }
        if (changedDialog) {
            VARIANT a{}, b{};
            boolProperty(&a, old.isDialog()); boolProperty(&b, node.isDialog());
            raiseProperty(p, UIA_IsDialogPropertyId, a, b);
            raiseProperty(p, UIA_IsWindowPatternAvailablePropertyId, a, b);
        }
        if (changedModal) {
            VARIANT a{}, b{};
            boolProperty(&a, old.modal); boolProperty(&b, node.modal);
            raiseProperty(p, UIA_WindowIsModalPropertyId, a, b);
        }
        if (changedHeading) {
            VARIANT a{}, b{};
            if (old.headingLevel()) intProperty(&a, old.headingLevel());
            if (node.headingLevel()) intProperty(&b, node.headingLevel());
            raiseProperty(p, UIA_HeadingLevelPropertyId, a, b);
        }
        if (changedLandmark) {
            VARIANT a{}, b{};
            if (old.landmarkType()) intProperty(&a, old.landmarkType());
            if (node.landmarkType()) intProperty(&b, node.landmarkType());
            raiseProperty(p, UIA_LandmarkTypePropertyId, a, b);
        }
        if (changedLandmarkName) {
            VARIANT a{}, b{};
            if (*old.customLandmark()) stringProperty(&a, old.customLandmark());
            if (*node.customLandmark()) stringProperty(&b, node.customLandmark());
            raiseProperty(p, UIA_LocalizedLandmarkTypePropertyId, a, b);
        }
        if (changedName) {
            VARIANT a{}, b{};
            stringProperty(&a, old.name); stringProperty(&b, node.name);
            raiseProperty(p, UIA_NamePropertyId, a, b);
        }
        if (changedValue && node.control == UIA_EditControlTypeId) {
            VARIANT a{}, b{};
            stringProperty(&a, old.valueText()); stringProperty(&b, node.valueText());
            raiseProperty(p, UIA_ValueValuePropertyId, a, b);
            if (node.field) UiaRaiseAutomationEvent(p, UIA_Text_TextChangedEventId);
        }
        if (changedTextSelection) UiaRaiseAutomationEvent(p, UIA_Text_TextSelectionChangedEventId);
        if (changedProtection) {
            VARIANT a{}, b{};
            boolProperty(&a, old.secure); boolProperty(&b, node.secure);
            raiseProperty(p, UIA_IsPasswordPropertyId, a, b);
        }
        if (changedTextPattern) {
            for (PROPERTYID property : {UIA_IsTextPatternAvailablePropertyId, UIA_IsTextPattern2AvailablePropertyId}) {
                VARIANT a{}, b{};
                boolProperty(&a, bool(old.field)); boolProperty(&b, bool(node.field));
                raiseProperty(p, property, a, b);
            }
        }
        if (changedRange) {
            VARIANT a{}, b{};
            a.vt = b.vt = VT_R8; a.dblVal = old.number; b.dblVal = node.number;
            raiseProperty(p, UIA_RangeValueValuePropertyId, a, b);
        }
        if (changedToggle) {
            VARIANT a{}, b{};
            intProperty(&a, old.toggle); intProperty(&b, node.toggle);
            raiseProperty(p, UIA_ToggleToggleStatePropertyId, a, b);
        }
        if (changedEnabled) {
            VARIANT a{}, b{};
            boolProperty(&a, !old.disabled); boolProperty(&b, !node.disabled);
            raiseProperty(p, UIA_IsEnabledPropertyId, a, b);
        }
        if (changedExpansion) {
            VARIANT a{}, b{};
            intProperty(&a, old.expanded ? ExpandCollapseState_Expanded : ExpandCollapseState_Collapsed);
            intProperty(&b, node.expanded ? ExpandCollapseState_Expanded : ExpandCollapseState_Collapsed);
            raiseProperty(p, UIA_ExpandCollapseExpandCollapseStatePropertyId, a, b);
        }
        if (changedGrid) {
            if (old.isTable() != node.isTable()) {
                VARIANT a{}, b{};
                boolProperty(&a, old.isTable()); boolProperty(&b, node.isTable());
                raiseProperty(p, UIA_IsGridPatternAvailablePropertyId, a, b);
                raiseProperty(p, UIA_IsTablePatternAvailablePropertyId, a, b);
            }
            if (node.isTable() && old.rowCount != node.rowCount) {
                VARIANT a{}, b{};
                if (old.isTable()) intProperty(&a, old.rowCount);
                intProperty(&b, node.rowCount);
                raiseProperty(p, UIA_GridRowCountPropertyId, a, b);
            }
            if (node.isTable() && old.columnCount != node.columnCount) {
                VARIANT a{}, b{};
                if (old.isTable()) intProperty(&a, old.columnCount);
                intProperty(&b, node.columnCount);
                raiseProperty(p, UIA_GridColumnCountPropertyId, a, b);
            }
        }
        if (changedGridItem) {
            if (old.supportsGridItem() != node.supportsGridItem()) {
                VARIANT a{}, b{};
                boolProperty(&a, old.supportsGridItem()); boolProperty(&b, node.supportsGridItem());
                raiseProperty(p, UIA_IsGridItemPatternAvailablePropertyId, a, b);
                raiseProperty(p, UIA_IsTableItemPatternAvailablePropertyId, a, b);
            }
            if (node.supportsGridItem() && old.effectiveRowIndex != node.effectiveRowIndex) {
                VARIANT a{}, b{};
                if (old.supportsGridItem()) intProperty(&a, old.effectiveRowIndex);
                intProperty(&b, node.effectiveRowIndex);
                raiseProperty(p, UIA_GridItemRowPropertyId, a, b);
            }
            if (node.supportsGridItem() && old.columnIndex != node.columnIndex) {
                VARIANT a{}, b{};
                if (old.supportsGridItem()) intProperty(&a, old.columnIndex);
                intProperty(&b, node.columnIndex);
                raiseProperty(p, UIA_GridItemColumnPropertyId, a, b);
            }
            if (node.supportsGridItem() && old.rowSpan != node.rowSpan) {
                VARIANT a{}, b{};
                if (old.supportsGridItem()) intProperty(&a, std::max(1, old.rowSpan));
                intProperty(&b, std::max(1, node.rowSpan));
                raiseProperty(p, UIA_GridItemRowSpanPropertyId, a, b);
            }
            if (node.supportsGridItem() && old.columnSpan != node.columnSpan) {
                VARIANT a{}, b{};
                if (old.supportsGridItem()) intProperty(&a, std::max(1, old.columnSpan));
                intProperty(&b, std::max(1, node.columnSpan));
                raiseProperty(p, UIA_GridItemColumnSpanPropertyId, a, b);
            }
        }
        if (changedLive) {
            VARIANT a{}, b{};
            intProperty(&a, old.live); intProperty(&b, node.live);
            raiseProperty(p, UIA_LiveSettingPropertyId, a, b);
        }
        if (node.live && (changedName || changedLive)) announceLive(p, node, resolveNotification());
        else if (node.live && changedValue) UiaRaiseAutomationEvent(p, UIA_LiveRegionChangedEventId);
        p->Release();
    }
    if (structureChanged && uiaListening) {
        Provider *p = new Provider(window, 0);
        UiaRaiseStructureChangedEvent(p, StructureChangeType_ChildrenInvalidated, nullptr, 0);
        p->Release();
    }
    if (uiaListening && (focusChanged || after.focused != before.focused))
        raiseFocus(window, after.focused, focusChanged);
    if (uiaListening && after.nodes.size() - addedNodes < before.nodes.size()) {
        // Like AccessKit's node_removed callback, record every removed SelectionItem.
        for (const auto &entry : before.nodes) {
            if (after.nodes.count(entry.first) == 0 && entry.second.supportsSelectionItem())
                recordSelection(entry.second, false);
        }
    }
    if (!selections.empty()) raiseSelectionChanges(window, after, selections);
    return (structureChanged ? RUNE_UIA_ROOT_REORDER : 0) | (moved ? RUNE_UIA_ROOT_MOVED : 0);
}
} // namespace

RuneUiaHost *rune_uia_attach(void *raw) {
    HWND hwnd = static_cast<HWND>(raw);
    if (!hwnd) return nullptr;
    std::unique_ptr<RuneUiaHost> host(new RuneUiaHost(hwnd));
    if (!SetWindowSubclass(hwnd, accessibilityProc, subclassID, reinterpret_cast<DWORD_PTR>(host.get()))) return nullptr;
    return host.release();
}
void rune_uia_on_demand(RuneUiaHost *host, void *context, void (*activate)(void *)) {
    if (!host) return;
    host->activationContext = context;
    host->activate = activate;
    // A reader that queried the HWND before the adapter attached should look again.
    if (host->attached) NotifyWinEvent(EVENT_OBJECT_REORDER, host->attached, OBJID_CLIENT, CHILDID_SELF);
}
void rune_uia_detach(RuneUiaHost *host) {
    if (!host) return;
    // Mark disconnected before taking provider references so in-flight UIA queries fail fast (#2959).
    host->window->disconnected.store(true, std::memory_order_release);
    auto takeProviders = [&]() {
        std::vector<Provider *> live;
        std::lock_guard<std::mutex> lock(host->window->lock);
        live.reserve(host->window->providers.size());
        for (Provider *p : host->window->providers) {
            if (p && p != host->root && p->tryAddRef()) live.push_back(p);
        }
        host->window->providers.clear();
        return live;
    };
    HWND hwnd;
    bool active;
    {
        std::lock_guard<std::mutex> lock(host->window->lock);
        hwnd = host->window->hwnd;
        host->window->hwnd = nullptr;
        active = host->window->active;
    }
    std::vector<Provider *> live = takeProviders();
    if (host->attached) RemoveWindowSubclass(host->attached, accessibilityProc, subclassID);
    if (hwnd && active && IsWindow(hwnd)) UiaReturnRawElementProvider(hwnd, 0, 0, nullptr);
    if (active) {
        UiaDisconnectProvider(static_cast<IRawElementProviderSimple *>(host->root));
        for (Provider *p : live) {
            UiaDisconnectProvider(static_cast<IRawElementProviderSimple *>(p));
            p->Release();
        }
        // Drain any providers created by an in-flight UIA call just before `disconnected` was observed.
        for (Provider *p : takeProviders()) {
            UiaDisconnectProvider(static_cast<IRawElementProviderSimple *>(p));
            p->Release();
        }
    } else {
        for (Provider *p : live) p->Release();
    }
    delete host;
}
uint64_t rune_uia_request_generation(const RuneUiaHost *host) {
    return host ? host->requestGeneration : 0;
}
static bool deactivateIdleTree(RuneUiaHost *host, uint64_t generation, ULONGLONG now, bool listening) {
    if (!host || !host->attached || listening || host->answeringDemand || host->beforeActivation ||
        generation != host->requestGeneration || now - host->lastRequest < 10000) return false;
    const auto oldWindow = host->window;
    Provider *oldRoot = host->root;
    {
        std::lock_guard<std::mutex> guard(oldWindow->lock);
        if (!oldWindow->active || !oldWindow->hwnd || !oldWindow->actions.empty() ||
            !oldRoot->hasSoleReference() || oldWindow->providers.size() != 1) return false;
        oldWindow->disconnected.store(true, std::memory_order_release);
        oldWindow->hwnd = nullptr;
        oldWindow->active = false;
    }
    // UIA may ask for the HWND's provider again inside DisconnectProvider.
    // Prepare a fresh inactive context first and disconnect outside all locks.
    host->window = std::make_shared<Window>(host->attached);
    host->root = new Provider(host->window, 0);
    host->published = false;
    host->staging.reset();
    UiaDisconnectProvider(static_cast<IRawElementProviderSimple *>(oldRoot));
    oldRoot->Release();
    return true;
}
int rune_uia_try_deactivate_idle(RuneUiaHost *host, uint64_t generation) {
    return deactivateIdleTree(host, generation, GetTickCount64(), UiaClientsAreListening() != FALSE);
}
int rune_uia_active(const RuneUiaHost *host) {
    if (!host) return 0;
    std::lock_guard<std::mutex> lock(host->window->lock);
    return host->window->active;
}
void rune_uia_begin(RuneUiaHost *host, const char *title) {
    host->staging = std::make_shared<Tree>();
    Node root;
    root.name = wide(title);
    host->staging->nodes.emplace(0, std::move(root));
}
void rune_uia_add(RuneUiaHost *host, RuneUiaNode info, const char *key, const char *role,
                  const char *name, const char *help, const char *value, const char *shortcut) {
    auto &tree = *host->staging;
    if (info.id <= 0 || tree.nodes.count(info.id)) return;
    auto parent = tree.nodes.find(info.parent);
    if (parent == tree.nodes.end()) return;
    Node n;
    n.id = info.id; n.parent = info.parent; n.control = controlType(role);
    n.key = wide(key); n.role = wide(role); n.name = wide(name);
    n.help = wide(help); n.shortcut = wide(shortcut);
    n.secure = info.secure || n.role == L"password-input"; if (!n.secure) n.value = wide(value);
    n.focusable = info.focusable; n.disabled = info.disabled; n.readOnly = info.read_only;
    n.contextMenu = info.context_menu; n.pressable = info.pressable; n.settable = info.settable; n.toggle = info.toggle; n.live = info.live;
    n.selected = info.selected; n.expanded = info.expanded; n.scrollItem = info.scroll_item;
    n.modal = info.modal;
    n.level = info.level; n.position = info.position; n.size = info.size_of_set;
    n.rowCount = info.row_count; n.columnCount = info.column_count;
    n.rowIndex = info.row_index; n.columnIndex = info.column_index;
    n.rowSpan = std::max(1, info.row_span); n.columnSpan = std::max(1, info.column_span);
    n.effectiveRowIndex = n.rowIndex >= 0 ? n.rowIndex
        : (parent->second.role == L"row" ? parent->second.rowIndex : -1);
    n.containingGrid = parent->second.isTableRole()
        ? (parent->second.isTable() ? parent->first : -1)
        : parent->second.containingGrid;
    n.hasRange = info.has_range; n.minimum = info.minimum; n.maximum = info.maximum;
    n.step = info.step; n.number = info.number;
    n.rect = {info.x, info.y, info.width, info.height};
    if (info.focused) tree.focused = n.id;
    n.selectionContainer = parent->second.isSelector() ? parent->first : parent->second.selectionContainer;
    parent->second.children.push_back(n.id);
    tree.nodes.emplace(n.id, std::move(n));
}
void rune_uia_set_scroll(RuneUiaHost *host, int32_t id, RuneUiaScrollAxis horizontal, RuneUiaScrollAxis vertical) {
    if (!host || !host->staging || id <= 0) return;
    auto found = host->staging->nodes.find(id);
    if (found == host->staging->nodes.end()) return;
    const RuneScrollMetrics pair{{horizontal}, {vertical}};
    if (pair.available()) found->second.scroll = std::make_shared<const RuneScrollMetrics>(pair);
}
void rune_uia_text_model(RuneUiaHost *host, int32_t id, int32_t anchor, int32_t focus,
                         const uint16_t *text, int32_t length, const int32_t *graphemes, int32_t count) {
    if (!host || !host->staging || count < 0 || (count && !graphemes) || length < 0 || (length && !text)) return;
    auto found = host->staging->nodes.find(id);
    if (found == host->staging->nodes.end()) return;
    auto &n = found->second;
    if (n.secure || n.control != UIA_EditControlTypeId || n.field) return;
    auto field = std::make_shared<RuneUiaTextContent>();
    if (count) {
        if (graphemes[0] != 0 || graphemes[count - 1] != length) return;
        for (int i = 1; i < count; ++i) if (graphemes[i] <= graphemes[i - 1]) return;
        field->characters.assign(graphemes, graphemes + count);
    } else {
        field->valueOnly = true;
        field->characters.reserve(static_cast<size_t>(length) + 1);
        uint64_t bytes = 0;
        for (int i = 0; i < length; ++i) {
            if (IS_LOW_SURROGATE(text[i])) continue;
            if (field->characters.size() % RuneUiaTextContent::scalarBlock == 0) field->byteBlocks.push_back(bytes);
            field->characters.push_back(i);
            bytes += RuneUiaTextContent::utf8Width(text[i]);
        }
        if (field->characters.size() % RuneUiaTextContent::scalarBlock == 0) field->byteBlocks.push_back(bytes);
        field->characters.push_back(length);
    }
    n.value.clear();
    if (length) field->text.assign(text, text + length);
    n.anchor = std::max(0, std::min(anchor, length));
    n.caret = std::max(0, std::min(focus, length));
    n.field = std::move(field);
}
void rune_uia_text_spelling(RuneUiaHost *host, int32_t id, const int32_t *pairs, int32_t count) {
    if (!host || !host->staging || !pairs || count <= 0 || count > INT32_MAX / 2) return;
    auto found = host->staging->nodes.find(id);
    if (found == host->staging->nodes.end() || found->second.secure || !found->second.field) return;
    auto &field = *found->second.field;
    const auto &points = field.characters;
    if (static_cast<size_t>(count) > field.text.size()) return;
    for (int i = 0; i < 2 * count; ++i) {
        if (i && pairs[i - 1] >= pairs[i]) return;
        if (!std::binary_search(points.begin(), points.end(), pairs[i])) return;
    }
    field.spelling.assign(pairs, pairs + 2 * count);
}
void rune_uia_text_geometry(RuneUiaHost *host, int32_t id, const RuneUiaTextCell *cells, int32_t count,
                            RuneUiaWordBreaks wordBreaks) {
    if (!host || !host->staging || !cells || count <= 0) return;
    auto found = host->staging->nodes.find(id);
    if (found == host->staging->nodes.end() || !found->second.field) return;
    auto &field = *found->second.field;
    if (field.valueOnly) {
        // A long or partially shaped field retains scalar document ranges.
        // The visible lines and caret line can start after a gap in the layout.
        int previousLine = -1;
        for (int i = 0; i < count; ++i) {
            const auto &cell = cells[i];
            if (cell.line < 0 || cell.line < previousLine || cell.start < 0 ||
                cell.end < cell.start || cell.end > field.characters.back()) return;
            previousLine = cell.line;
        }
        field.cells.assign(cells, cells + count);
        return;
    }
    std::vector<int> lineStarts;
    for (int i = 0; i < count;) {
        const int line = cells[i].line;
        if (line != static_cast<int>(lineStarts.size())) return;
        int offset = cells[i].start;
        while (i < count && cells[i].line == line) {
            if (cells[i].start < 0 || cells[i].end < cells[i].start || cells[i].end > field.characters.back()) return;
            offset = std::min(offset, static_cast<int>(cells[i].start));
            ++i;
        }
        auto at = std::lower_bound(field.characters.begin(), field.characters.end(), offset);
        if (at == field.characters.end() || *at != offset) return;
        const int start = static_cast<int>(at - field.characters.begin());
        if (lineStarts.empty() ? start != 0 : start < lineStarts.back()) return;
        lineStarts.push_back(start);
    }
    field.lineStarts = std::move(lineStarts);
    field.wordBreaks = wordBreaks;
    field.cells.assign(cells, cells + count);
}
uint32_t rune_uia_commit_changes(RuneUiaHost *host) {
    const bool focused = nativeFocus(host->attached);
    if (!host->staging && (!host->beforeActivation || host->answeringDemand)) {
        updateHostFocus(host, focused);
        return 0;
    }
    const auto window = host->window;
    std::shared_ptr<const Tree> before, after = std::move(host->staging);
    bool active, focusChanged;
    {
        std::lock_guard<std::mutex> lock(window->lock);
        before = window->tree;
        if (after) window->tree = after;
        else after = window->tree;
        active = window->active && window->hwnd;
        focusChanged = window->focused != focused;
        window->focused = focused;
    }
    const bool first = !host->published;
    host->published = true;
    // The first caller receives the new tree directly. Raising UIA events from inside
    // WM_GETOBJECT can enter UIA again while it is resolving this window's provider.
    if (host->answeringDemand) {
        host->beforeActivation = std::move(before);
        return 0;
    }
    if (first || host->beforeActivation) focusChanged = focused;
    if (host->beforeActivation) before = std::move(host->beforeActivation);
    if (first && !active && host->attached) {
        // A reader may have queried the HWND before the first semantic tree existed.
        NotifyWinEvent(EVENT_OBJECT_REORDER, host->attached, OBJID_CLIENT, CHILDID_SELF);
    }
    if (active) {
        const bool uia = UiaClientsAreListening() != FALSE;
        if (uia || IsWinEventHookInstalled(EVENT_OBJECT_REORDER) || IsWinEventHookInstalled(EVENT_OBJECT_LOCATIONCHANGE)) {
            return raiseChanges(window, *before, *after, focusChanged, uia);
        }
    }
    return 0;
}
void rune_uia_notify_root_changes(RuneUiaHost *host, uint32_t events) {
    if (!host || !events) return;
    const auto window = host->window;
    if (events & RUNE_UIA_ROOT_REORDER) {
        Snapshot s(*window, 0);
        if (s.node) NotifyWinEvent(EVENT_OBJECT_REORDER, s.hwnd, OBJID_CLIENT, CHILDID_SELF);
    }
    if (events & RUNE_UIA_ROOT_MOVED) {
        Snapshot s(*window, 0);
        if (s.node) NotifyWinEvent(EVENT_OBJECT_LOCATIONCHANGE, s.hwnd, OBJID_CLIENT, CHILDID_SELF);
    }
}
void rune_uia_commit(RuneUiaHost *host) {
    rune_uia_notify_root_changes(host, rune_uia_commit_changes(host));
}
int rune_uia_pop_scroll(RuneUiaHost *host, RuneUiaScrollRequest *request) {
    if (!host || !request) return 0;
    std::lock_guard<std::mutex> lock(host->window->lock);
    auto &queue = host->window->actions;
    if (queue.empty() || !queue.front().scroll.id) return 0;
    *request = queue.front().scroll;
    queue.pop_front();
    return 1;
}
int rune_uia_pop(RuneUiaHost *host, int32_t *id, int32_t *action, char **text, double *number) {
    Action next;
    {
        std::lock_guard<std::mutex> lock(host->window->lock);
        if (host->window->actions.empty() || host->window->actions.front().scroll.id || host->window->actions.front().selectionText) return 0;
        next = std::move(host->window->actions.front());
        host->window->actions.pop_front();
    }
    *id = next.id; *action = next.kind; *number = next.number; *text = nullptr;
    if (next.kind == RUNE_UIA_FOCUS) {
        Snapshot s(*host->window, next.id);
        if (s.node) SetFocus(s.hwnd);
    }
    if (next.kind == RUNE_UIA_SET_TEXT) {
        const int bytes = WideCharToMultiByte(CP_UTF8, 0, next.text.c_str(), -1, nullptr, 0, nullptr, nullptr);
        *text = static_cast<char *>(malloc(bytes));
        if (*text) WideCharToMultiByte(CP_UTF8, 0, next.text.c_str(), -1, *text, bytes, nullptr, nullptr);
    }
    return 1;
}
int rune_uia_pop_text_selection(RuneUiaHost *host, int32_t *id, int32_t *start, int32_t *end, char **expected, int32_t *byteCount) {
    Action next;
    {
        std::lock_guard<std::mutex> lock(host->window->lock);
        if (host->window->actions.empty() || !host->window->actions.front().selectionText) return 0;
        next = std::move(host->window->actions.front());
        host->window->actions.pop_front();
    }
    *id = next.id; *start = next.start; *end = next.end;
    const auto &model = next.selectionText->text;
    const int length = static_cast<int>(model.size());
    *byteCount = length ? WideCharToMultiByte(CP_UTF8, 0, model.data(), length, nullptr, 0, nullptr, nullptr) : 0;
    *expected = static_cast<char *>(malloc(static_cast<size_t>(*byteCount) + 1));
    if (*expected) {
        if (*byteCount) WideCharToMultiByte(CP_UTF8, 0, model.data(), length, *expected, *byteCount, nullptr, nullptr);
        (*expected)[*byteCount] = 0;
    }
    return 1;
}
void rune_uia_free_text(char *text) { free(text); }
#endif
