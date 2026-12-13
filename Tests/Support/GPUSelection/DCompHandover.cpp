#include "../../../Sources/CRuneWin32/DCompHandover.hpp"
#include <cassert>
#include <cstddef>
#include <cstdio>
#include <string>

struct Calls {
    std::string order;
    int fail = 0;

    int step(char name, int bit) {
        order.push_back(name);
        return (fail & bit) ? -bit : 0;
    }
    int SetContent(std::nullptr_t) { return step('C', 1); }
    int RemoveAllVisuals() { return step('V', 2); }
    int SetRoot(std::nullptr_t) { return step('R', 4); }
    int Commit() { return step('D', 8); }
    int WaitForCommitCompletion() { return step('W', 16); }
};

struct SeparateVisual {
    Calls *record;
    char name;
    int SetContent(std::nullptr_t) { return record->step('C', 1); }
    int RemoveAllVisuals() { return record->step(name, 2); }
};

int main() {
    for (int errors = 0; errors < 32; ++errors) {
        Calls log;
        log.fail = errors;
        RuneDComp::teardown(&log, &log, &log, &log);
        assert(log.order == "CVRD");
        log.order.clear();
        SeparateVisual ui{&log, 'U'}, root{&log, 'B'};
        RuneDComp::teardown(&ui, &root, &log, &log);
        assert(log.order == "CUBRD");
        log.order.clear();
        RuneDComp::teardown<Calls, Calls, Calls>(nullptr, nullptr, &log, &log);
        assert(log.order == "RD");
        log.order.clear();
        const int result = RuneDComp::commitAndWait(&log);
        assert(log.order == ((errors & 8) ? "D" : "DW"));
        assert(result == ((errors & 8) ? -8 : (errors & 16) ? -16 : 0));
    }
    std::puts("DirectComposition teardown and synchronization passed");
}
