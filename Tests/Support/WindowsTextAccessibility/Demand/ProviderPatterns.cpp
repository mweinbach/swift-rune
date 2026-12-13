// Test the native provider without installing a screen reader or taking desktop focus.
#define NOMINMAX
#include <windows.h>
#include <uiautomation.h>
#include <cstdio>
#include <cstdlib>
#include <thread>

static int fallbacks;
static HRESULT captureEvent(IRawElementProviderSimple *, EVENTID id) {
    if (id == UIA_LiveRegionChangedEventId) ++fallbacks;
    return S_OK;
}
#undef NOMINMAX
#define UiaRaiseAutomationEvent captureEvent
#include "../../../../Sources/CRuneWin32/RuneAccessibility.cpp"
#undef UiaRaiseAutomationEvent

namespace {
void check(bool ok, int line) {
    if (!ok) {
        std::fprintf(stderr, "ProviderPatterns.cpp failed at line %d\n", line);
        std::exit(1);
    }
}
#define CHECK(condition) check((condition), __LINE__)

void expectHeaders(HRESULT hr, SAFEARRAY *const &items, std::initializer_list<const wchar_t *> expected) {
    CHECK(hr == S_OK && items);
    LONG count = 0;
    CHECK(SafeArrayGetUBound(items, 1, &count) == S_OK);
    CHECK(count + 1 == static_cast<LONG>(expected.size()));
    LONG i = 0;
    for (const wchar_t *key : expected) {
        IUnknown *item = nullptr;
        CHECK(SafeArrayGetElement(items, &i, &item) == S_OK && item);
        IRawElementProviderSimple *simple = nullptr;
        CHECK(item->QueryInterface(IID_PPV_ARGS(&simple)) == S_OK);
        VARIANT id{};
        CHECK(simple->GetPropertyValue(UIA_AutomationIdPropertyId, &id) == S_OK);
        CHECK(id.vt == VT_BSTR && std::wcscmp(id.bstrVal, key) == 0);
        VariantClear(&id);
        simple->Release();
        item->Release();
        ++i;
    }
    CHECK(SafeArrayDestroy(items) == S_OK);
}

void checkBoundsOnlyUpdates(RuneUiaHost &host) {
    Tree before{};
    auto &label = before.nodes[1];
    label.id = 1;
    label.role = L"text";
    label.field = std::make_shared<RuneUiaTextContent>();
    label.field->text = L"Hello";
    label.caret = 2;
    Tree after = before;
    after.nodes[1].rect.top += 10;
    auto providerCount = [&]() {
        std::lock_guard<std::mutex> lock(host.window->lock);
        return host.window->providers.size();
    };
    const size_t initial = providerCount();
    CHECK(raiseChanges(host.window, before, after, false, true) == RUNE_UIA_ROOT_MOVED);
    CHECK(providerCount() == initial);
    CHECK(raiseChanges(host.window, after, after, false, true) == 0);
    after.nodes[1].children.push_back(2);
    CHECK(raiseChanges(host.window, before, after, false, false)
          == (RUNE_UIA_ROOT_MOVED | RUNE_UIA_ROOT_REORDER));
    CHECK(providerCount() == initial);
}

void checkScroll(RuneUiaHost &host) {
    rune_uia_begin(&host, "Scroll");
    RuneUiaNode item{};
    item.id = 1;
    rune_uia_add(&host, item, "board", "scroll-view", "", "", "", "");
    const RuneUiaScrollAxis horizontal{50, 0, 200, 200, 1, 1, 1};
    const RuneUiaScrollAxis vertical{45, 0, 180, 60, 1, 1, 1};
    rune_uia_set_scroll(&host, 1, horizontal, vertical);
    item.id = 2;
    rune_uia_add(&host, item, "vertical", "scroll-view", "", "", "", "");
    rune_uia_set_scroll(&host, 2, {}, vertical);
    item.id = 3;
    rune_uia_add(&host, item, "readOnly", "scroll-view", "", "", "", "");
    rune_uia_set_scroll(&host, 3, {}, {30, 0, 100, 100, 0, 0, 0});
    rune_uia_commit(&host);
    Provider board(host.window, 1), column(host.window, 2), proxy(host.window, 3);
    IUnknown *pattern = nullptr;
    CHECK(proxy.GetPatternProvider(UIA_ScrollPatternId, &pattern) == S_OK && !pattern);
    CHECK(board.GetPatternProvider(UIA_ScrollPatternId, &pattern) == S_OK && pattern);
    IScrollProvider *provider = nullptr;
    CHECK(pattern->QueryInterface(IID_PPV_ARGS(&provider)) == S_OK && provider);
    pattern->Release();
    double value = 0;
    CHECK(provider->get_HorizontalScrollPercent(&value) == S_OK && value == 25);
    CHECK(provider->get_HorizontalViewSize(&value) == S_OK && value == 50);
    CHECK(provider->get_VerticalViewSize(&value) == S_OK && value == 25);
    CHECK(column.get_HorizontalScrollPercent(&value) == S_OK && value == -1);
    CHECK(column.get_HorizontalViewSize(&value) == S_OK && value == 100);
    CHECK(column.Scroll(ScrollAmount_SmallIncrement, ScrollAmount_LargeIncrement) == static_cast<HRESULT>(UIA_E_INVALIDOPERATION));
    CHECK(column.SetScrollPercent(30, -1) == static_cast<HRESULT>(UIA_E_INVALIDOPERATION));
    CHECK(provider->SetScrollPercent(-1, -1) == S_OK);
    CHECK(provider->SetScrollPercent(101, 0) == E_INVALIDARG);
    CHECK(provider->SetScrollPercent(NAN, 0) == E_INVALIDARG);
    RuneUiaScrollRequest request{};
    CHECK(!rune_uia_pop_scroll(&host, &request));
    CHECK(provider->Scroll(ScrollAmount_LargeDecrement, ScrollAmount_SmallIncrement) == S_OK);
    CHECK(provider->SetScrollPercent(75, -1) == S_OK);
    CHECK(provider->SetScrollPercent(-1, 50) == S_OK);
    CHECK(rune_uia_pop_scroll(&host, &request) && request.id == 1);
    CHECK(request.x_steps == -2 && request.y_steps == 1);
    CHECK(rune_uia_pop_scroll(&host, &request) && request.set_x && !request.set_y && request.x == 150);
    CHECK(rune_uia_pop_scroll(&host, &request) && !request.set_x && request.set_y && request.y == 90);
    CHECK(!rune_uia_pop_scroll(&host, &request));
    provider->Release();
}

void checkTable(RuneUiaHost &host) {
    rune_uia_begin(&host, "Sales");
    auto add = [&](int id, int parent, const char *role, const char *key,
                   int row = -1, int column = -1, int height = 1, int width = 1) {
        RuneUiaNode n{};
        n.id = id; n.parent = parent;
        n.row_count = 4; n.column_count = 3;
        n.row_index = row; n.column_index = column;
        n.row_span = height; n.column_span = width;
        rune_uia_add(&host, n, key, role, key, "", "", "");
    };
    add(1, 0, "table", "outer");
    add(2, 1, "rowgroup", "head");
    add(3, 2, "row", "top", 0);
    add(4, 3, "columnheader", "Metric", -1, 0, 2);
    add(5, 3, "columnheader", "Q1", -1, 1, 1, 2);
    add(6, 2, "row", "months", 1);
    add(7, 6, "columnheader", "Jan", -1, 1);
    add(8, 6, "columnheader", "Feb", -1, 2);
    add(9, 1, "row", "body", 2);
    add(10, 9, "rowheader", "Revenue", -1, 0, 2);
    add(11, 9, "gridcell", "January", -1, 1);
    add(12, 1, "cell", "Total", 3, 1, 1, 2);
    add(13, 12, "treegrid", "inner");
    add(14, 13, "columnheader", "Nested", 0, 1);
    add(15, 13, "cell", "Details", 1, 1);
    host.answeringDemand = true;
    rune_uia_commit(&host);
    host.answeringDemand = false;
    CHECK(host.beforeActivation != nullptr);
    rune_uia_commit(&host);
    CHECK(!host.beforeActivation);

    Provider table(host.window, 1), month(host.window, 7), total(host.window, 12);
    Provider nested(host.window, 15), first(host.window, 5), january(host.window, 11);
    IUnknown *pattern = nullptr;
    CHECK(table.GetPatternProvider(UIA_TablePatternId, &pattern) == S_OK && pattern);
    ITableProvider *rows = nullptr;
    CHECK(pattern->QueryInterface(IID_PPV_ARGS(&rows)) == S_OK && rows);
    pattern->Release();
    RowOrColumnMajor major{};
    CHECK(rows->get_RowOrColumnMajor(&major) == S_OK && major == RowOrColumnMajor_RowMajor);
    SAFEARRAY *items = nullptr;
    expectHeaders(rows->GetColumnHeaders(&items), items, {L"Metric", L"Q1", L"Jan", L"Feb"});
    expectHeaders(rows->GetRowHeaders(&items), items, {L"Revenue"});
    rows->Release();
    CHECK(table.GetPatternProvider(UIA_TableItemPatternId, &pattern) == S_OK && !pattern);
    CHECK(total.GetPatternProvider(UIA_TablePatternId, &pattern) == S_OK && !pattern);
    CHECK(total.GetPatternProvider(UIA_TableItemPatternId, &pattern) == S_OK && pattern);
    ITableItemProvider *cell = nullptr;
    CHECK(pattern->QueryInterface(IID_PPV_ARGS(&cell)) == S_OK);
    pattern->Release();
    expectHeaders(cell->GetColumnHeaderItems(&items), items, {L"Q1", L"Jan", L"Feb"});
    expectHeaders(cell->GetRowHeaderItems(&items), items, {L"Revenue"});
    expectHeaders(month.GetColumnHeaderItems(&items), items, {L"Q1"});
    expectHeaders(first.GetColumnHeaderItems(&items), items, {});
    expectHeaders(january.GetColumnHeaderItems(&items), items, {L"Q1", L"Jan"});
    expectHeaders(nested.GetColumnHeaderItems(&items), items, {L"Nested"});
    rune_uia_begin(&host, "Empty");
    rune_uia_commit(&host);
    CHECK(cell->GetColumnHeaderItems(&items) == static_cast<HRESULT>(UIA_E_ELEMENTNOTAVAILABLE) && !items);
    cell->Release();
}

static HRESULT response;
static int calls;
static NotificationProcessing lastProcessing;
HRESULT WINAPI notification(IRawElementProviderSimple *, NotificationKind kind,
                            NotificationProcessing processing, BSTR display, BSTR activity) {
    CHECK(kind == NotificationKind_Other);
    CHECK(std::wcscmp(display, L"Ready") == 0);
    CHECK(std::wcscmp(activity, L"accesskit.live.0000000000000000000000000000002a") == 0);
    ++calls;
    lastProcessing = processing;
    return response;
}

void checkAnnouncements(RuneUiaHost &host) {
    Node node;
    node.id = 42;
    node.live = 1;
    node.name = L"\u200b \tReady\u3000\n";
    announceLive(host.root, node, notification);
    CHECK(calls == 1 && lastProcessing == NotificationProcessing_All && !fallbacks);
    node.live = 2;
    announceLive(host.root, node, notification);
    CHECK(calls == 2 && lastProcessing == NotificationProcessing_ImportantMostRecent);
    response = E_NOTIMPL;
    announceLive(host.root, node, notification);
    announceLive(host.root, node, nullptr);
    CHECK(calls == 3 && fallbacks == 2);
    response = E_FAIL;
    announceLive(host.root, node, notification);
    CHECK(calls == 4 && fallbacks == 2);
    node.secure = true;
    announceLive(host.root, node, notification);
    node.secure = false;
    node.live = 0;
    announceLive(host.root, node, notification);
    node.live = 1;
    node.name = L"\u200b \r\n\u202f";
    announceLive(host.root, node, notification);
    CHECK(calls == 4 && fallbacks == 2);
}

void checkIdle(RuneUiaHost &host) {
    host.window->active = true;
    host.lastRequest = 50;
    host.requestGeneration = 4;
    CHECK(!deactivateIdleTree(&host, 4, 10049, false));
    CHECK(!deactivateIdleTree(&host, 4, 10050, true));
    CHECK(!deactivateIdleTree(&host, 3, 10050, false));
    host.root->AddRef();
    CHECK(!deactivateIdleTree(&host, 4, 10050, false));
    host.root->Release();
    {
        Provider retained(host.window, 1);
        CHECK(!deactivateIdleTree(&host, 4, 10050, false));
    }
    CHECK(deactivateIdleTree(&host, 4, 10050, false));
    CHECK(!rune_uia_active(&host));
    CHECK(!host.published && host.window->tree->nodes.size() == 1);
    checkScroll(host);
}

void checkFocus(RuneUiaHost &host) {
    updateHostFocus(&host, true);
    std::thread reader([&] {
        IRawElementProviderFragment *focus = nullptr;
        CHECK(host.root->GetFocus(&focus) == S_OK && focus);
        focus->Release();
    });
    reader.join();
    updateHostFocus(&host, false);
    IRawElementProviderFragment *focus = nullptr;
    CHECK(host.root->GetFocus(&focus) == S_OK && !focus);
}
} // namespace

int main() {
    HWND hwnd = CreateWindowExW(0, L"STATIC", L"", WS_OVERLAPPED, 0, 0, 100, 80,
                                nullptr, nullptr, GetModuleHandleW(nullptr), nullptr);
    CHECK(hwnd != nullptr);
    {
        RuneUiaHost host(hwnd);
        checkBoundsOnlyUpdates(host);
        checkScroll(host);
        checkTable(host);
        checkAnnouncements(host);
        checkFocus(host);
        checkIdle(host);
    }
    DestroyWindow(hwnd);
    std::puts("UI Automation table patterns, notifications and owner-thread focus passed");
}
