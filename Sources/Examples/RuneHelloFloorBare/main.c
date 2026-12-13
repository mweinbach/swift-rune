// Keep the measurement executable independent of Rune and the Swift runtime.
#include "CRuneHelloFloorBare.h"

int main(int argc, char **argv) {
    return rune_hello_floor_bare(argc > 1 ? argv[1] : "win32", argc > 2 ? argv[2] : "frame");
}
