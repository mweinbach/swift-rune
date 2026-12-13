#pragma once

#include "WindowsToastHistory.hpp"
#include <algorithm>
#include <deque>
#include <limits>
#include <string>
#include <utility>
#include <vector>

// Platform-independent sequencing and reconciliation. All strings here are
// owned copies: worker messages never retain the caller's UTF-16 pointers,
// handles, or activation contexts.
namespace rune_notify {
using Name = std::wstring;
using Sequence = std::uint64_t;
constexpr std::size_t removal_queue_cap = 256;
constexpr unsigned history_open_attempts = 3;
constexpr std::size_t max_tracked_apps = 8;
constexpr unsigned probe_attempts = 3;

// Retained for the standalone reducer tests of the older threadpool policy.
class WorkerGate {
    unsigned failures = 0, skips = 0;
    bool running = false, disabled = false;
public:
    enum Decision { launch, reuse, drop };
    Decision acquire() {
        if (disabled) return drop;
        if (running) return reuse;
        if (skips) { --skips; return drop; }
        return launch;
    }
    void started() { running = true; }
    void stopped() { running = false; failures = skips = 0; }
    void failed() {
        running = false;
        if (++failures >= 3) disabled = true;
        else skips = 64;
    }
    void apartmentFailed() { running = false; disabled = true; }
};

struct Target {
    Name tag, group;
    Sequence seq;  // Retain each target's own cutoff through batch coalescing.
};

inline void mergeTarget(std::vector<Target>& into, Target target, std::size_t limit = max_click_retention) {
    for (auto& prior : into) {
        if (prior.tag == target.tag && prior.group == target.group) {
            prior.seq = std::max(prior.seq, target.seq);
            return;
        }
    }
    if (into.size() == limit) into.erase(into.begin());
    into.push_back(std::move(target));
}

struct Removal {
    Name app;
    Name group;  // Nonempty for RemoveGroup. The targets are its detached tags.
    Sequence seq;
    std::vector<Target> targets;
    // A queue entry combines Rust's known pairs and unresolved tags in
    // insertion order, but each class has its own budget. A long list of
    // unknown tags must not displace a previously detached, known target.
    void merge(Target incoming) {
        std::size_t count = 0;
        const bool unresolved = incoming.group.empty();
        for (auto& prior : targets) {
            if (prior.group.empty() != unresolved) continue;
            ++count;
            if (prior.tag == incoming.tag && prior.group == incoming.group) {
                prior.seq = std::max(prior.seq, incoming.seq);
                return;
            }
        }
        if (count < max_click_retention) targets.push_back(std::move(incoming));
    }
    void add(const Name& tag, const Name& groupName = {}) {
        merge({tag, groupName, seq});
    }
};

using RemovalQueue = std::deque<Removal>;
inline void enqueue(RemovalQueue& queue, Removal item, std::size_t limit = removal_queue_cap) {
    for (auto& prior : queue) {
        if (prior.app == item.app && prior.group == item.group) {
            prior.seq = std::max(prior.seq, item.seq);
            for (auto& target : item.targets) prior.merge(std::move(target));
            return;
        }
    }
    if (queue.size() >= std::max<std::size_t>(limit, 1)) queue.pop_front();
    queue.push_back(std::move(item));
}

// Called under the removal queue lock, except while a batch is owned by
// the MTA. Retrying an unavailable center queues the old requests first,
// allowing more recent submissions to supersede their cutoffs.
class RemovalBatches {
    RemovalQueue pending;
    bool scheduled = false;
    unsigned failures = 0;
public:
    bool submit(Removal item) {
        enqueue(pending, std::move(item));
        if (scheduled) return false;
        scheduled = true;
        return true;
    }
    void unavailable() noexcept { scheduled = false; }
    void take(RemovalQueue& batch) noexcept { batch.swap(pending); }
    bool finish(RemovalQueue& batch, bool centerUnavailable) {
        if (centerUnavailable && ++failures < history_open_attempts) {
            pending.swap(batch);
            for (auto& newer : batch) enqueue(pending, std::move(newer));
        } else {
            failures = 0;
        }
        scheduled = !pending.empty();
        return scheduled;
    }
};

// Separate from the short-lived click handlers. Delayed removes must honor
// replacements even if retention = 1 or a post is inside notifier->Show.
class PostLedger {
    struct Entry {
        Name app, tag, group;
        Sequence seq, previous;
        bool reserved;
    };
    std::deque<Entry> posted;
    std::deque<Entry> displaced;
    Sequence next = 1;

public:
    Sequence sequence() {
        const auto seq = next;
        if (next != std::numeric_limits<Sequence>::max()) ++next;
        return seq;
    }
    Sequence reserve(const Name& app, const Name& tag, const Name& group) {
        auto old = std::find_if(posted.begin(), posted.end(), [&](const auto& p) {
            return p.app == app && p.tag == tag && p.group == group;
        });
        auto seq = sequence();
        const Sequence previous = old == posted.end() ? 0 : old->seq;
        if (old != posted.end()) posted.erase(old);
        if (posted.size() >= max_click_retention) posted.pop_front();
        posted.push_back({app, tag, group, seq, previous, true});
        return seq;
    }

    void cancel(Sequence seq) {
        for (auto i = posted.begin(); i != posted.end(); ++i) {
            if (i->seq != seq || !i->reserved) continue;
            if (i->previous == 0) posted.erase(i);
            else { i->seq = i->previous; i->reserved = false; }
            return;
        }
    }

    void commit(Sequence seq) {
        for (auto& p : posted) {
            if (p.seq != seq) continue;
            p.reserved = false;
            p.previous = p.seq;
            auto current = [&](const auto& old) {
                return old.app == p.app && old.tag == p.tag && old.group == p.group;
            };
            displaced.erase(std::remove_if(displaced.begin(), displaced.end(), current), displaced.end());
            return;
        }
    }

    void remember(const Name& app, const Name& tag, const Name& group, bool replacing) {
        if (!replacing && group == L"rune") return;
        for (auto i = displaced.begin(); i != displaced.end(); ++i) {
            if (i->app == app && i->tag == tag && i->group == group) { displaced.erase(i); break; }
        }
        if (displaced.size() >= max_click_retention) displaced.pop_front();
        displaced.push_back({app, tag, group, 0, 0, false});
    }

    void takeTag(Removal& item, const Name& tag, const Name& retainedGroup = {}) {
        bool resolved = !retainedGroup.empty();
        if (resolved) item.add(tag, retainedGroup);
        for (auto i = displaced.begin(); i != displaced.end();) {
            if (i->app == item.app && i->tag == tag) {
                resolved = true;
                item.add(i->tag, i->group);
                i = displaced.erase(i);
            } else ++i;
        }
        if (!resolved) item.add(tag);
    }
    void takeGroup(Removal& item) {
        for (auto i = displaced.begin(); i != displaced.end();) {
            if (i->app == item.app && i->group == item.group) {
                item.add(i->tag, i->group);
                i = displaced.erase(i);
            } else ++i;
        }
    }

    bool postedAfter(const Name& app, const Name& group, Sequence seq, const Name* tag = nullptr) const {
        return std::any_of(posted.begin(), posted.end(), [&](const auto& p) {
            return p.seq > seq && p.app == app && p.group == group && (!tag || p.tag == *tag);
        });
    }
};

struct Effect {
    enum Kind { removeTag, removeGroup, query } kind;
    Name app;
    Target target;
    std::vector<Target> detached;
};

class Effects {
    std::deque<Effect> entries;
public:
    bool empty() const { return entries.empty(); }
    std::size_t size() const { return entries.size(); }
    Effect take() {
        Effect front = std::move(entries.front());
        entries.pop_front();
        return front;
    }

    // Only merge with effects that have not yet executed. A follow-up
    // generated by a probe may legitimately have the same name as an earlier
    // removal that is no longer queued.
    void push(Effect e) {
        for (auto& prior : entries) {
            if (prior.kind == e.kind && prior.app == e.app && prior.target.tag == e.target.tag &&
                prior.target.group == e.target.group) {
                prior.target.seq = std::max(prior.target.seq, e.target.seq);
                for (auto& detached : e.detached) mergeTarget(prior.detached, std::move(detached));
                return;
            }
        }
        entries.push_back(std::move(e));
    }
    void tag(const Name& app, Target t) { push({Effect::removeTag, app, std::move(t), {}}); }
};

// One complete, successful enumeration per app resolves tags left over
// from a prior process. An unavailable center or malformed partial list must
// not turn into a successful empty cache.
class PrebootHistory {
    enum State { unprobed, probing, retryWait, reconciled, giveUp };
    struct App {
        Name name;
        State state = unprobed;
        unsigned failures = 0;
        std::vector<Target> pendingTags, pendingGroups, entries;
        explicit App(Name value) : name(std::move(value)) {}
        void probe(Effects& effects) {
            if (state != unprobed && state != retryWait) return;
            state = probing;
            effects.push({Effect::query, name, {{}, {}, 0}, {}});
        }
    };
    std::deque<App> apps;
    App& forApp(const Name& name) {
        for (auto& app : apps) if (app.name == name) return app;
        if (apps.size() >= max_tracked_apps) apps.pop_front();
        apps.emplace_back(name);
        return apps.back();
    }

public:
    void clear() noexcept { apps.clear(); }

    void process(Removal item, Effects& effects) {
        auto& app = forApp(item.app);
        if (!item.group.empty()) {
            if (app.state == reconciled) {
                auto match = [&](const auto& old) {
                    if (old.group != item.group) return false;
                    item.add(old.tag, old.group);
                    return true;
                };
                app.entries.erase(std::remove_if(app.entries.begin(), app.entries.end(), match), app.entries.end());
            }
            effects.push({Effect::removeGroup, item.app, {{}, item.group, item.seq}, std::move(item.targets)});
            return;
        }
        bool needsProbe = app.state == retryWait;
        for (auto& t : item.targets) {
            bool unknown = t.group.empty();
            if (app.state == reconciled) {
                auto match = [&](const auto& old) {
                    if (old.tag != t.tag || (!unknown && old.group != t.group)) return false;
                    if (unknown && old.group != L"rune") effects.tag(item.app, {old.tag, old.group, t.seq});
                    return true;
                };
                app.entries.erase(std::remove_if(app.entries.begin(), app.entries.end(), match), app.entries.end());
            } else if (unknown && app.state != giveUp) {
                mergeTarget(app.pendingTags, t);
                needsProbe = true;
            }
            if (unknown) t.group = L"rune";
            effects.tag(item.app, std::move(t));
        }
        if (needsProbe) app.probe(effects);
    }

    void supersededGroup(const Name& name, const Name& group, Sequence seq, Effects& effects) {
        auto& app = forApp(name);
        if (app.state == reconciled) {
            auto match = [&](const auto& old) {
                if (old.group != group) return false;
                effects.tag(name, {old.tag, group, seq});
                return true;
            };
            app.entries.erase(std::remove_if(app.entries.begin(), app.entries.end(), match), app.entries.end());
        } else if (app.state != giveUp) {
            mergeTarget(app.pendingGroups, {{}, group, seq});
            app.probe(effects);
        }
    }

    void failed(const Name& name) {
        auto& app = forApp(name);
        if (app.state != probing) return;
        if (++app.failures < probe_attempts) {
            app.state = retryWait;
        } else {
            app.state = giveUp;
            app.pendingTags.clear();
            app.pendingGroups.clear();
        }
    }

    void loaded(const Name& name, std::vector<Target> history, Effects& effects) {
        auto& app = forApp(name);
        if (app.state != probing) return;
        for (auto& t : history) {
            if (t.tag.empty() || t.group.empty()) continue;
            const auto tag = std::find_if(app.pendingTags.begin(), app.pendingTags.end(),
                                          [&](const auto& p) { return p.tag == t.tag; });
            const auto group = std::find_if(app.pendingGroups.begin(), app.pendingGroups.end(),
                                            [&](const auto& p) { return p.group == t.group; });
            if (tag == app.pendingTags.end() && group == app.pendingGroups.end()) {
                mergeTarget(app.entries, std::move(t));
                continue;
            }
            if (group != app.pendingGroups.end() || t.group != L"rune") {
                t.seq = std::max(tag == app.pendingTags.end() ? 0 : tag->seq,
                                 group == app.pendingGroups.end() ? 0 : group->seq);
                effects.tag(name, std::move(t));
            }
        }
        app.state = reconciled;
        app.pendingTags.clear();
        app.pendingGroups.clear();
    }
};
}
