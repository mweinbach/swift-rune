#pragma once

// A submission may need to reveal a composition target, restore a detached
// resize surface, signal readiness and lift the startup cloak. Share the
// expensive GPU wait between those gates, but recheck removal for each one.
class RuneFrameIdleWait {
    bool didWait = false;
    bool completed = false;
public:
    template<typename Poll, typename Alive>
    bool waitLive(Poll poll, Alive alive) {
        if (!didWait) {
            completed = poll();
            didWait = true;
        }
        return completed && alive();
    }
};
