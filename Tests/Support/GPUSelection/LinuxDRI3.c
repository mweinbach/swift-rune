#define _POSIX_C_SOURCE 200809L
#include "LinuxDRI3.h"
#include <assert.h>
#include <fcntl.h>
#include <stdio.h>

int main(void) {
    uint64_t number = 0;
    int source = open("/dev/null", O_RDONLY);
    struct stat st;
    assert(source >= 0 && !fstat(source, &st));
    for (unsigned major = 0; major <= 2; major++) {
        int copy = dup(source);
        assert(copy >= 0);
        assert(rune_dri3_consume(major, 1, &copy, &number) == (major >= 1));
        assert(fcntl(copy, F_GETFD) == -1);
    }
    assert(number == (uint64_t)st.st_rdev);
    int extra[] = {dup(source), dup(source)};
    assert(!rune_dri3_consume(1, 2, extra, &number));
    assert(fcntl(extra[0], F_GETFD) == -1 && fcntl(extra[1], F_GETFD) == -1);
    int regular = open("/dev", O_RDONLY);
    assert(regular >= 0 && !rune_dri3_consume(1, 1, &regular, &number));
    assert(fcntl(regular, F_GETFD) == -1);
    assert(!rune_dri3_consume(1, 0, NULL, &number));
    close(source);
    int found = rune_x11_probe_device(&number);
    printf("X11 DRI3 probe %s\n", found ? "identified a character device" : "selected the system fallback");
    return 0;
}
