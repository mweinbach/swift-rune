// The same state machines run in the Windows threadpool callback. This
// fixture neither registers an AUMID nor deletes any real notifications.
#include "../../../Sources/CRuneNotify/WindowsToastRemoval.hpp"
#include <cassert>

using namespace rune_notify;

static Removal tags(Name app, Sequence seq, const Name& first, const Name& group = {}) {
    Removal event{std::move(app), {}, seq, {}};
    event.add(first, group);
    return event;
}

static void expectTag(Effects& effects, Name app, Sequence seq, Name tag, Name group) {
    assert(!effects.empty());
    auto item = effects.take();
    assert(item.kind == Effect::removeTag && app == item.app && seq == item.target.seq);
    assert(tag == item.target.tag && group == item.target.group);
}

static void expectQuery(Effects& effects, const Name& app) {
    assert(!effects.empty());
    auto item = effects.take();
    assert(item.kind == Effect::query && item.app == app);
}

static void isolatedAndReconciled() {
    PrebootHistory history;
    Effects effects;
    history.process(tags(L"one", 2, L"x", L"known"), effects);
    expectTag(effects, L"one", 2, L"x", L"known");
    assert(effects.empty());
    history.process(tags(L"one", 4, L"y"), effects);
    history.process(tags(L"two", 5, L"y"), effects);
    expectTag(effects, L"one", 4, L"y", L"rune");
    expectQuery(effects, L"one");
    expectTag(effects, L"two", 5, L"y", L"rune");
    expectQuery(effects, L"two");
    history.loaded(L"one", {{L"y", L"g:old", 0}, {L"y", L"g:old", 0}, {L"y", L"rune", 0},
                            {L"x", L"g:old", 0}, {L"z", L"g:keep", 0}, {L"", L"bad", 0}}, effects);
    expectTag(effects, L"one", 4, L"y", L"g:old");
    history.loaded(L"two", {{L"y", L"g:two", 0}}, effects);
    expectTag(effects, L"two", 5, L"y", L"g:two");
    assert(effects.empty());
    history.process(tags(L"one", 6, L"x", L"g:old"), effects);
    expectTag(effects, L"one", 6, L"x", L"g:old");
    history.process(tags(L"one", 7, L"x"), effects);
    expectTag(effects, L"one", 7, L"x", L"rune");
    assert(effects.empty());
    history.process({L"one", L"g:keep", 8, {{L"x", L"g:keep", 8}}}, effects);
    auto group = effects.take();
    assert(group.kind == Effect::removeGroup && group.detached.size() == 2);
    assert(group.detached[1].tag == L"z");
    history.supersededGroup(L"one", L"g:keep", 8, effects);
    assert(effects.empty());

    for (unsigned i = 0; i < max_tracked_apps; ++i) {
        history.process(tags(std::to_wstring(i), 9, L"x", L"g"), effects);
        effects.take();
    }
    history.process(tags(L"one", 10, L"new"), effects);
    effects.take();
    expectQuery(effects, L"one");
}

static void retryAndSupersededGroups() {
    PrebootHistory history;
    Effects effects;
    history.process(tags(L"one", 1, L"a"), effects);
    effects.take();
    expectQuery(effects, L"one");
    history.failed(L"one");
    history.process(tags(L"one", 2, L"b", L"known"), effects);
    effects.take();
    expectQuery(effects, L"one");
    history.supersededGroup(L"one", L"old", 3, effects);
    assert(effects.empty());
    history.failed(L"one");
    history.supersededGroup(L"one", L"old", 4, effects);
    expectQuery(effects, L"one");
    history.process(tags(L"one", 7, L"a"), effects);
    expectTag(effects, L"one", 7, L"a", L"rune");
    history.loaded(L"one", {{L"a", L"old", 0}, {L"b", L"old", 0},
                             {L"c", L"new", 0}, {L"c", L"", 0}}, effects);
    expectTag(effects, L"one", 7, L"a", L"old");
    expectTag(effects, L"one", 4, L"b", L"old");
    assert(effects.empty());
    history.supersededGroup(L"one", L"new", 5, effects);
    expectTag(effects, L"one", 5, L"c", L"new");
    for (unsigned n = 0; n < probe_attempts; ++n) {
        history.process(tags(L"two", 8, L"x"), effects);
        expectTag(effects, L"two", 8, L"x", L"rune");
        expectQuery(effects, L"two");
        history.failed(L"two");
    }
    history.process(tags(L"two", 9, L"x"), effects);
    expectTag(effects, L"two", 9, L"x", L"rune");
    history.supersededGroup(L"two", L"foo", 9, effects);
    assert(effects.empty());
}

static void gateAndBoundedCoalescing() {
    WorkerGate gate;
    assert(gate.acquire() == WorkerGate::launch);
    for (int failure = 0; failure < 3; ++failure) {
        gate.failed();
        for (int i = 0; i < 64; ++i) assert(gate.acquire() == WorkerGate::drop);
        if (failure < 2) assert(gate.acquire() == WorkerGate::launch);
    }
    assert(gate.acquire() == WorkerGate::drop);
    WorkerGate working;
    working.started();
    assert(working.acquire() == WorkerGate::reuse);
    working.stopped();
    assert(working.acquire() == WorkerGate::launch);
    working.apartmentFailed();
    assert(working.acquire() == WorkerGate::drop);

    RemovalQueue pending;
    for (unsigned i = 0; i < removal_queue_cap + 10; ++i)
        enqueue(pending, tags(L"app", i, std::to_wstring(i)), 4);
    assert(pending.size() == 1 && pending.front().targets.size() == removal_queue_cap + 10);
    // Coalescing another tag must not let an older removal erase a post
    // made between the two operations. Only matching targets inherit seq.
    assert(pending.front().targets[0].seq == 0);
    enqueue(pending, tags(L"app", 499, L"1"), 2);
    assert(pending.front().targets[1].seq == 499);
    enqueue(pending, {L"app", L"g", 500, {{L"a", L"g", 500}}}, 2);
    enqueue(pending, {L"app", L"g", 501, {{L"b", L"g", 501}}}, 2);
    assert(pending.size() == 2 && pending.back().targets.size() == 2);
    enqueue(pending, tags(L"third", 1, L"x"), 2);
    assert(pending.size() == 2 && pending.front().group == L"g");
    Effects effects;
    PrebootHistory history;
    history.process({L"app", L"g", 1, {{L"a", L"g", 1}}}, effects);
    history.process({L"app", L"g", 3, {{L"b", L"g", 3}}}, effects);
    auto merged = effects.take();
    assert(merged.target.seq == 3 && merged.detached.size() == 2 && effects.empty());
}

static void queueBudgetsKeepKnownAndUnresolvedTagsIndependent() {
    RemovalQueue queue;
    Removal batch{L"app", {}, 1, {}};
    for (std::size_t i = 0; i < max_click_retention; ++i) {
        batch.targets.push_back({std::to_wstring(i), {}, 1});
    }
    enqueue(queue, std::move(batch));
    enqueue(queue, tags(L"app", 2, L"known", L"team"));
    enqueue(queue, tags(L"app", 3, L"tooMany"));
    enqueue(queue, tags(L"app", 4, L"0"));
    const auto& targets = queue.front().targets;
    assert(targets.size() == max_click_retention + 1);
    assert(targets.front().tag == L"0" && targets.front().seq == 4);
    assert(targets.back().tag == L"known" && targets.back().group == L"team");

    Removal pending{L"app", {}, 5, {}};
    for (std::size_t i = 0; i < max_click_retention; ++i) {
        pending.targets.push_back({std::to_wstring(i), L"team", 5});
    }
    pending.add(L"unknown");
    pending.add(L"overflow", L"team");
    assert(pending.targets.size() == max_click_retention + 1);
    assert(pending.targets.front().tag == L"0" && pending.targets.back().group.empty());
}

static void replacementAndOrdering() {
    const Name tag = L"same";
    PostLedger posts;
    auto first = posts.reserve(L"app", tag, L"rune");
    posts.commit(first);
    auto removal = posts.sequence();
    auto show = posts.reserve(L"app", tag, L"rune");
    assert(posts.postedAfter(L"app", L"rune", removal, &tag));
    assert(!posts.postedAfter(L"other", L"rune", removal, &tag));
    posts.cancel(show);
    assert(!posts.postedAfter(L"app", L"rune", removal, &tag));
    assert(posts.postedAfter(L"app", L"rune", first - 1, &tag));

    const auto replacement = posts.reserve(L"app", tag, L"team");
    posts.remember(L"app", tag, L"rune", true);
    posts.commit(replacement);
    assert(posts.postedAfter(L"app", L"team", removal));
    Removal item{L"app", {}, posts.sequence(), {}};
    posts.takeTag(item, tag, L"team");
    assert(item.targets.size() == 2);
    assert(item.targets[0].group == L"team" && item.targets[1].group == L"rune");
    posts.remember(L"app", tag, L"team", false);
    posts.remember(L"app", tag, L"team", false);
    posts.remember(L"app", L"another", L"rune", false);
    Removal grouped{L"app", L"team", posts.sequence(), {}};
    posts.takeGroup(grouped);
    assert(grouped.targets.size() == 1 && grouped.targets[0].tag == tag);
    assert(posts.postedAfter(L"app", L"team", removal, &tag));
    Removal after{L"app", {}, posts.sequence(), {}};
    posts.takeTag(after, tag);
    posts.takeTag(after, L"another");
    assert(after.targets.size() == 2 && after.targets[0].group.empty() && after.targets[1].group.empty());
}

int main() {
    isolatedAndReconciled();
    retryAndSupersededGroups();
    gateAndBoundedCoalescing();
    queueBudgetsKeepKnownAndUnresolvedTagsIndependent();
    replacementAndOrdering();
}
