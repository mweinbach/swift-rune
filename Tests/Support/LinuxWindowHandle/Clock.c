// Include a libc header before the public umbrella to catch accidental
// dependencies on feature-test macros in an ordinary ISO C translation unit.
#include <assert.h>
#include <fcntl.h>
#include "RuneDesktopServices.h"

int main(void) {
    int timer = rune_clock_open_timer();
    assert(timer >= 0);
    assert((fcntl(timer, F_GETFD) & FD_CLOEXEC) != 0);
    assert((fcntl(timer, F_GETFL) & O_NONBLOCK) != 0);
    assert(rune_clock_arm_timer(timer) == 0);
    assert(rune_clock_drain_timer(timer) == 0);
    assert(close(timer) == 0);
    return 0;
}
