#ifdef _WIN32
#define WIN32_LEAN_AND_MEAN
#ifndef NOMINMAX
#define NOMINMAX
#endif
#include <windows.h>
#include <roapi.h>
#include <windows.data.xml.dom.h>
#include <windows.ui.notifications.h>
#include <wrl.h>
#include <wrl/wrappers/corewrappers.h>
#include <memory>
#include <new>
#include "include/RuneNotifyToast.h"
#include "WindowsToastRemoval.hpp"
#include "WindowsToastApartment.hpp"
#include "WindowsToastMta.hpp"

namespace {
using namespace ABI::Windows::Data::Xml::Dom;
using namespace ABI::Windows::UI::Notifications;
namespace Foundation = ABI::Windows::Foundation;
namespace Collections = Foundation::Collections;
using Microsoft::WRL::ComPtr;
using Microsoft::WRL::Wrappers::HString;
using Microsoft::WRL::Wrappers::HStringReference;
using Dispatcher = rune_notify::MtaDispatcher<rune_notify::ToastApartment>;

// The apartment owns live WinRT objects for the lifetime of this process.
// Pin the DLL before spawning, and never join a thread under the loader lock.
Dispatcher* apartment() {
    static auto* dispatcher = []() -> Dispatcher* {
        static const char anchor = 0;
        HMODULE pin = nullptr;
        if (!GetModuleHandleExW(GET_MODULE_HANDLE_EX_FLAG_FROM_ADDRESS | GET_MODULE_HANDLE_EX_FLAG_PIN,
                                reinterpret_cast<LPCWSTR>(&anchor), &pin)) return nullptr;
        return new Dispatcher();
    }();
    return dispatcher;
}

template<class F>
int32_t onApartment(F action, int32_t fallback = E_FAIL) noexcept {
    try {
        auto* dispatcher = apartment();
        int32_t result = fallback;
        if (dispatcher && dispatcher->runSync([&] { result = action(); })) return result;
    } catch (...) {}
    return fallback;
}

// Windows limits ToastGeneric to five actions. Rune's XML adds at most one
// input per action. HSTRINGs own the UTF-16 buffers during the Swift callback.
struct ReplyFields {
    HString keys[5], values[5];
    RuneNotifyInput fields[5];
    size_t count = 0;

    void read(IInspectable *args) {
        using Pair = Collections::IKeyValuePair<HSTRING, IInspectable *>;
        ComPtr<IToastActivatedEventArgs2> reply;
        ComPtr<Collections::IPropertySet> properties;
        ComPtr<Collections::IIterable<Pair *>> iterable;
        ComPtr<Collections::IIterator<Pair *>> entries;
        if (FAILED(args->QueryInterface(IID_PPV_ARGS(&reply))) ||
            FAILED(reply->get_UserInput(&properties)) || !properties ||
            FAILED(properties.As(&iterable)) || FAILED(iterable->First(&entries)) || !entries) return;

        boolean more = false;
        if (FAILED(entries->get_HasCurrent(&more))) return;
        while (more && count < ARRAYSIZE(fields)) {
            ComPtr<Pair> pair;
            ComPtr<IInspectable> object;
            ComPtr<Foundation::IPropertyValue> property;
            if (SUCCEEDED(entries->get_Current(&pair)) && pair &&
                SUCCEEDED(pair->get_Key(keys[count].ReleaseAndGetAddressOf())) &&
                SUCCEEDED(pair->get_Value(&object)) && object && SUCCEEDED(object.As(&property)) &&
                SUCCEEDED(property->GetString(values[count].ReleaseAndGetAddressOf()))) {
                fields[count] = { keys[count].GetRawBuffer(nullptr), values[count].GetRawBuffer(nullptr) };
                ++count;
            }
            if (FAILED(entries->MoveNext(&more))) break;
        }
    }
};

struct PostedToast {
    // Use ordinary strings for bookkeeping so cancellation and lookup can
    // run under the registry lock without entering WinRT, even for reads.
    rune_notify::Name app, tag, group, id;
    rune_notify::ActivationGate gate;
    ComPtr<IToastNotification> toast;
    EventRegistrationToken token{};
    bool attached = false;

    bool matches(const wchar_t *appID, const wchar_t *toastTag) const noexcept {
        return app == appID && tag == toastTag;
    }

    bool matches_group(const wchar_t *appID, const wchar_t *name) const noexcept {
        return app == appID && group == name;
    }

    ~PostedToast() {
        gate.cancel();
        if (attached) toast->remove_Activated(token);
    }

    HRESULT attach(RuneNotifyActivation activate, void *context) {
        using Handler = Foundation::ITypedEventHandler<ToastNotification *, IInspectable *>;
        using AgileHandler = Microsoft::WRL::Implements<
            Microsoft::WRL::RuntimeClassFlags<Microsoft::WRL::ClassicCom>, Handler, Microsoft::WRL::FtmBase>;
        auto handler = Microsoft::WRL::Callback<AgileHandler>(
            [activate, context, click = gate](IToastNotification *, IInspectable *args) -> HRESULT {
                if (!click.isLive()) return S_OK;
                ComPtr<IToastActivatedEventArgs> activation;
                HString arguments;
                if (!args) return E_POINTER;
                HRESULT hr = args->QueryInterface(IID_PPV_ARGS(&activation));
                if (FAILED(hr)) return hr;
                hr = activation->get_Arguments(arguments.GetAddressOf());
                if (FAILED(hr)) return hr;
                ReplyFields reply;
                reply.read(args);
                if (!click.isLive()) return S_OK;
                activate(context, arguments.GetRawBuffer(nullptr), reply.fields, reply.count);
                return S_OK;
            });
        if (!handler) return E_OUTOFMEMORY;
        const HRESULT status = toast->add_Activated(handler.Get(), &token);
        attached = SUCCEEDED(status);
        return status;
    }
};

// Entries remain reachable while Windows can deliver a click. A newer toast
// with the same (app, tag) replaces its previous registration, even at capacity.
SRWLOCK historyLock = SRWLOCK_INIT;
using ToastHistory = rune_notify::ToastHistory<PostedToast>;
struct ToastRegistry {
    ToastHistory history;
    rune_notify::PostLedger ledger;
};

// The worker can still be processing a removal during CRT shutdown.
ToastRegistry& registry() {
    static auto* state = new ToastRegistry;
    return *state;
}

class Locked {
    SRWLOCK &lock;
public:
    explicit Locked(SRWLOCK &lock) : lock(lock) { AcquireSRWLockExclusive(&lock); }
    ~Locked() { ReleaseSRWLockExclusive(&lock); }
    Locked(const Locked&) = delete;
    Locked& operator=(const Locked&) = delete;
};

// Created outside the registry lock. Cancellation always happens inside it,
// but detached handles can only be released back on their own apartment.
// If the worker cannot accept work, keep the disabled handles alive instead
// of releasing apartment-bound objects on the caller's thread.
struct Detached {
    ToastHistory::Evictions items; // only the first count entries are initialized
    size_t count = 0;
    enum Mode { deferred, wait, onWorker } mode;

    explicit Detached(Mode mode = deferred) : mode(mode) {}
    void add(PostedToast* entry) noexcept {
        entry->gate.cancel();
        items[count++] = entry;
    }
    void cancel(size_t n) noexcept {
        count = n;
        for (size_t i = 0; i < count; ++i) items[i]->gate.cancel();
    }
    void destroy() const noexcept {
        for (size_t i = 0; i < count; ++i) delete items[i];
    }
    ~Detached() {
        if (!count) return;
        if (mode == onWorker) { destroy(); return; }
        try {
            auto* dispatcher = apartment();
            if (!dispatcher) return;
            if (mode == wait) {
                dispatcher->runSync([this] { destroy(); });
            } else {
                std::vector<PostedToast*> retired(items.begin(), items.begin() + count);
                dispatcher->tryAsync([entries = std::move(retired)] {
                    for (auto* entry : entries) delete entry;
                });
            }
        } catch (...) {}
    }
};

void remember(const PostedToast& old, bool replacing) {
    registry().ledger.remember(old.app, old.tag, old.group, replacing);
}

int32_t permission(IToastNotifier *notifier) {
    NotificationSetting setting = NotificationSetting_Enabled;
    HRESULT result = notifier->get_Setting(&setting);
    return rune_notify::resolve_setting(result, static_cast<int32_t>(setting));
}

// Expiration is best-effort on older Windows releases. WinRT measures
// DateTime from the same epoch as FILETIME, in 100-nanosecond ticks.
void setExpiration(IToastNotification *toast, int64_t ttl) {
    if (ttl <= 0) return;
    FILETIME now;
    GetSystemTimeAsFileTime(&now);
    const uint64_t ticks = (uint64_t(now.dwHighDateTime) << 32) | now.dwLowDateTime;
    Foundation::DateTime when{};
    when.UniversalTime = ticks >= uint64_t(INT64_MAX - ttl) ? INT64_MAX : int64_t(ticks) + ttl;
    ComPtr<Foundation::IPropertyValueStatics> factory;
    ComPtr<IInspectable> object;
    ComPtr<Foundation::IReference<Foundation::DateTime>> date;
    if (SUCCEEDED(RoGetActivationFactory(HStringReference(RuntimeClass_Windows_Foundation_PropertyValue).Get(),
                                        IID_PPV_ARGS(&factory))) &&
        SUCCEEDED(factory->CreateDateTime(when, &object)) && object &&
        SUCCEEDED(object.As(&date))) {
        toast->put_ExpirationTime(date.Get());
    }
}

HRESULT makeToast(const wchar_t *xml, int presentation, int64_t ttl, PostedToast &entry) {
    ComPtr<IInspectable> object;
    HRESULT hr = RoActivateInstance(HStringReference(RuntimeClass_Windows_Data_Xml_Dom_XmlDocument).Get(), &object);
    if (FAILED(hr)) return hr;
    ComPtr<IXmlDocumentIO> loader;
    if (FAILED(hr = object.As(&loader))) return hr;
    if (FAILED(hr = loader->LoadXml(HStringReference(xml).Get()))) return hr;
    ComPtr<IXmlDocument> document;
    if (FAILED(hr = object.As(&document))) return hr;

    ComPtr<IToastNotificationFactory> factory;
    if (FAILED(hr = RoGetActivationFactory(HStringReference(RuntimeClass_Windows_UI_Notifications_ToastNotification).Get(),
                                            IID_PPV_ARGS(&factory)))) return hr;
    if (FAILED(hr = factory->CreateToastNotification(document.Get(), &entry.toast))) return hr;
    ComPtr<IToastNotification2> options;
    if (FAILED(hr = entry.toast.As(&options))) return hr;
    if (FAILED(hr = options->put_Tag(HStringReference(entry.tag.c_str()).Get()))) return hr;
    if (FAILED(hr = options->put_Group(HStringReference(entry.group.c_str()).Get()))) return hr;
    setExpiration(entry.toast.Get(), ttl);
    if (presentation == 2) {
        ComPtr<IToastNotification4> priority;
        hr = entry.toast.As(&priority);
        if (hr == E_NOINTERFACE) return S_OK;
        if (FAILED(hr)) return hr;
        return priority->put_Priority(ToastNotificationPriority_High);
    }
    return options->put_SuppressPopup(presentation == 1);
}
}

int32_t rune_notify_windows_show(const wchar_t *app, const wchar_t *xml, const wchar_t *tag,
                                 int presentation, RuneNotifyActivation activate, void *context) {
    if (!tag) return E_INVALIDARG;
    return rune_notify_windows_show_options(app, xml, tag, L"rune", tag, uint32_t(wcslen(tag)),
                                            presentation, 0, activate, context);
}

int32_t rune_notify_windows_show_options(const wchar_t *app, const wchar_t *xml,
        const wchar_t *tag, const wchar_t *group, const wchar_t *id, uint32_t id_length,
        int presentation, int64_t ttl, RuneNotifyActivation activate, void *context) {
    if (!app || !*app || !xml || !tag || !group || !*group || !id ||
        presentation < 0 || presentation > 2) return E_INVALIDARG;
    return onApartment([=]() -> int32_t {
        auto entry = std::make_unique<PostedToast>();
        entry->app = app;
        entry->tag = tag;
        entry->group = group;
        entry->id.assign(id, id_length);

        ComPtr<IToastNotificationManagerStatics> manager;
        HRESULT hr = RoGetActivationFactory(
            HStringReference(RuntimeClass_Windows_UI_Notifications_ToastNotificationManager).Get(),
            IID_PPV_ARGS(&manager));
        if (FAILED(hr)) return hr;
        ComPtr<IToastNotifier> notifier;
        if (FAILED(hr = manager->CreateToastNotifierWithId(HStringReference(app).Get(), &notifier))) return hr;
        if (permission(notifier.Get()) != NotificationSetting_Enabled) return E_ACCESSDENIED;
        if (FAILED(hr = makeToast(xml, presentation, ttl, *entry))) return hr;
        if (activate && FAILED(hr = entry->attach(activate, context))) return hr;

        auto& posted = registry();
        rune_notify::Sequence seq;
        {
            Locked data(historyLock);
            seq = posted.ledger.reserve(app, tag, group);
        }
        hr = notifier->Show(entry->toast.Get());
        // Destruction order is significant: revocation may invoke user code.
        std::unique_ptr<PostedToast> previous;
        {
            Locked data(historyLock);
            if (SUCCEEDED(hr)) {
                previous.reset(activate ? posted.history.insert(app, tag, entry.release())
                                        : posted.history.remove(app, tag));
                if (previous) previous->gate.cancel();
                if (previous) remember(*previous, previous->matches(app, tag));
                posted.ledger.commit(seq);
                if (!activate) posted.ledger.remember(app, tag, group, true);
            } else {
                entry->gate.cancel();
                posted.ledger.cancel(seq);
            }
        }
        return hr;
    });
}

namespace {
HRESULT getCenter(ComPtr<IToastNotificationHistory> &center) {
    ComPtr<IToastNotificationManagerStatics2> manager;
    HRESULT hr = RoGetActivationFactory(HStringReference(RuntimeClass_Windows_UI_Notifications_ToastNotificationManager).Get(),
                                         IID_PPV_ARGS(&manager));
    if (FAILED(hr)) return hr;
    return manager->get_History(&center);
}

// Enumerate a single WinRT history snapshot. Grouped toasts can be older
// than this process, or their in-process callbacks may already have expired.
template<class Visit>
HRESULT visitHistory(IToastNotificationHistory *center, const wchar_t *app, Visit visit, bool complete = false) {
    ComPtr<IToastNotificationHistory2> query;
    HRESULT hr = center->QueryInterface(IID_PPV_ARGS(&query));
    if (FAILED(hr)) return hr;
    ComPtr<Collections::IVectorView<ToastNotification *>> toasts;
    if (FAILED(hr = query->GetHistoryWithId(HStringReference(app).Get(), &toasts))) return hr;
    UINT32 count = 0;
    if (!toasts) return E_UNEXPECTED;
    if (FAILED(hr = toasts->get_Size(&count))) return hr;
    for (UINT32 i = 0; i < count; ++i) {
        ComPtr<IToastNotification> toast;
        ComPtr<IToastNotification2> options;
        if (FAILED(toasts->GetAt(i, &toast)) || !toast || FAILED(toast.As(&options))) {
            if (complete) return E_FAIL;
            continue;
        }
        HString tag, group;
        const auto tagStatus = options->get_Tag(tag.GetAddressOf());
        const auto groupStatus = options->get_Group(group.GetAddressOf());
        if (complete && (FAILED(tagStatus) || FAILED(groupStatus))) return E_FAIL;
        visit(toast.Get(), tag, group);
    }
    return S_OK;
}

struct RemovalWorker {
    SRWLOCK lock = SRWLOCK_INIT;
    rune_notify::RemovalBatches batches;
    rune_notify::PrebootHistory preboot; // only the MTA accesses this
};

RemovalWorker& removals() {
    static auto* state = new RemovalWorker;
    return *state;
}

// A post may have reserved a sequence and entered Show while the caller
// planned this removal. Retire such a late registration only if the exact
// group and tag are still due. The worker serializes all WinRT effects.
bool canRemove(const rune_notify::Name& app, const rune_notify::Target& target, bool group) {
    auto& posted = registry();
    Detached stale(Detached::onWorker);
    Locked data(historyLock);
    if (posted.ledger.postedAfter(app, target.group, target.seq, group ? nullptr : &target.tag)) return false;
    if (group) {
        stale.cancel(posted.history.remove_group(app.c_str(), target.group.c_str(), stale.items));
    } else if (auto* entry = posted.history.remove_tag_in_group(app.c_str(), target.tag.c_str(),
                                                               target.group.c_str())) {
        stale.add(entry);
    }
    return true;
}

void applyEffects(IToastNotificationHistory *center, rune_notify::Effects& effects) {
    using namespace rune_notify;
    auto& worker = removals();
    while (!effects.empty()) {
        Effect effect = effects.take();
        const auto& app = effect.app;
        const auto& key = effect.target;
        HStringReference application(app.c_str());
        if (effect.kind == Effect::query) {
            std::vector<Target> entries;
            HRESULT status = visitHistory(center, app.c_str(),
                [&](IToastNotification *, const HString& tag, const HString& group) {
                    if (entries.size() < max_click_retention) {
                        entries.push_back({tag.GetRawBuffer(nullptr), group.GetRawBuffer(nullptr), 0});
                    }
                }, true);
            if (SUCCEEDED(status)) worker.preboot.loaded(app, std::move(entries), effects);
            else worker.preboot.failed(app);
            continue;
        }
        HStringReference group(key.group.c_str());
        if (effect.kind == Effect::removeTag) {
            if (canRemove(app, key, false)) {
                center->RemoveGroupedTagWithId(HStringReference(key.tag.c_str()).Get(),
                                               group.Get(), application.Get());
            }
            continue;
        }
        if (canRemove(app, key, true)) {
            center->RemoveGroupWithId(group.Get(), application.Get());
            continue;
        }
        // A later post protects this group from wholesale deletion.
        // Remove its older detached tags and resolve any preboot tags.
        for (const auto& target : effect.detached) {
            if (canRemove(app, target, false)) {
                center->RemoveGroupedTagWithId(HStringReference(target.tag.c_str()).Get(),
                                               group.Get(), application.Get());
            }
        }
        worker.preboot.supersededGroup(app, key.group, key.seq, effects);
    }
}

void drainRemovals() noexcept;

bool scheduleDrain(RemovalWorker& worker) noexcept {
    try {
        auto* dispatcher = apartment();
        if (dispatcher && dispatcher->tryAsync(drainRemovals)) return true;
    } catch (...) {}
    // Retain pending work so a later caller can retry a failed launch.
    Locked queue(worker.lock);
    worker.batches.unavailable();
    return false;
}

// One bounded snapshot per turn. Send retries to the back of the MTA queue
// so a failing Action Center never blocks new posts and permission queries.
void drainRemovals() noexcept {
    using namespace rune_notify;
    auto& worker = removals();
    try {
        RemovalQueue batch;
        {
            Locked queue(worker.lock);
            worker.batches.take(batch);
        }
        bool unavailable = false;
        try {
            ComPtr<IToastNotificationHistory> center;
            unavailable = FAILED(getCenter(center)) || !center;
            if (!unavailable) {
                Effects effects;
                for (auto& item : batch) worker.preboot.process(std::move(item), effects);
                applyEffects(center.Get(), effects);
            }
        } catch (...) {
            worker.preboot.clear();
        }
        {
            Locked queue(worker.lock);
            if (!worker.batches.finish(batch, unavailable)) return;
        }
        scheduleDrain(worker);
    } catch (...) {
        Locked queue(worker.lock);
        worker.batches.unavailable();
    }
}

HRESULT submitRemoval(rune_notify::Removal item) {
    auto& worker = removals();
    {
        Locked queue(worker.lock);
        if (!worker.batches.submit(std::move(item))) return S_OK;
    }
    return scheduleDrain(worker) ? S_OK : E_FAIL;
}
}

int32_t rune_notify_windows_remove(const wchar_t *app, const wchar_t *tag) {
    return rune_notify_windows_remove_tags(app, &tag, 1);
}

int32_t rune_notify_windows_remove_tags(const wchar_t *app, const wchar_t *const *tags, size_t count) {
    if (!app || !*app || (!tags && count)) return E_INVALIDARG;
    if (!count) return S_OK;
    for (size_t i = 0; i < count; ++i) if (!tags[i]) return E_INVALIDARG;
    try {
        rune_notify::Removal item{app, {}, 0, {}};
        {
            Detached old;
            Locked data(historyLock);
            auto& posted = registry();
            item.seq = posted.ledger.sequence();
            for (size_t i = 0; i < count; ++i) {
                const auto duplicate = std::any_of(item.targets.begin(), item.targets.end(),
                    [&](const auto& target) { return target.tag == tags[i]; });
                if (duplicate) continue;
                auto* entry = posted.history.remove(app, tags[i]);
                if (entry) old.add(entry);
                posted.ledger.takeTag(item, tags[i], entry ? entry->group : L"");
            }
        }
        return submitRemoval(std::move(item));
    } catch (...) { return E_OUTOFMEMORY; }
}

int32_t rune_notify_windows_remove_group(const wchar_t *app, const wchar_t *group) {
    if (!app || !*app || !group || !*group) return E_INVALIDARG;
    try {
        rune_notify::Removal item{app, group, 0, {}};
        {
            Detached old;
            Locked data(historyLock);
            auto& posted = registry();
            item.seq = posted.ledger.sequence();
            old.cancel(posted.history.remove_group(app, group, old.items));
            for (size_t i = 0; i < old.count; ++i) item.add(old.items[i]->tag, group);
            posted.ledger.takeGroup(item);
        }
        return submitRemoval(std::move(item));
    } catch (...) { return E_OUTOFMEMORY; }
}

int32_t rune_notify_windows_delivered(const wchar_t *app, RuneNotifyToastSummary callback, void *context) {
    if (!app || !*app || !callback) return E_INVALIDARG;
    return onApartment([=]() -> int32_t {
        ComPtr<IToastNotificationHistory> center;
        HRESULT hr = getCenter(center);
        if (FAILED(hr) || !center) return FAILED(hr) ? hr : E_UNEXPECTED;
        return visitHistory(center.Get(), app, [&](IToastNotification *toast, const HString &tag, const HString &group) {
            HString title;
            const auto* key = tag.GetRawBuffer(nullptr);
            rune_notify::Name id;
            {
                Locked data(historyLock);
                const auto* entry = registry().history.find(app, key);
                id = entry ? entry->id : key;
            }
            ComPtr<IXmlDocument> document;
            ComPtr<IXmlNodeList> elements;
            ComPtr<IXmlNode> node;
            ComPtr<IXmlNodeSerializer> text;
            if (SUCCEEDED(toast->get_Content(&document)) && document &&
                SUCCEEDED(document->GetElementsByTagName(HStringReference(L"text").Get(), &elements)) && elements &&
                SUCCEEDED(elements->Item(0, &node)) && node && SUCCEEDED(node.As(&text))) {
                text->get_InnerText(title.GetAddressOf());
            }
            callback(context, id.data(), static_cast<uint32_t>(id.size()),
                     group.GetRawBuffer(nullptr), title.GetRawBuffer(nullptr));
        });
    });
}

int32_t rune_notify_windows_setting(const wchar_t *app) {
    if (!app || !*app) return -1;
    return onApartment([=]() -> int32_t {
        ComPtr<IToastNotificationManagerStatics> manager;
        if (FAILED(RoGetActivationFactory(
                HStringReference(RuntimeClass_Windows_UI_Notifications_ToastNotificationManager).Get(),
                IID_PPV_ARGS(&manager)))) return -1;
        ComPtr<IToastNotifier> notifier;
        if (FAILED(manager->CreateToastNotifierWithId(HStringReference(app).Get(), &notifier))) return -1;
        return permission(notifier.Get());
    }, -1);
}

uint32_t rune_notify_windows_set_click_retention(uint32_t limit) {
    try {
        Detached old(Detached::wait);
        Locked data(historyLock);
        auto& history = registry().history;
        old.cancel(history.set_limit(limit, old.items));
        for (size_t i = 0; i < old.count; ++i) remember(*old.items[i], false);
        return static_cast<uint32_t>(history.limit());
    } catch (...) { return 0; }
}
#endif
