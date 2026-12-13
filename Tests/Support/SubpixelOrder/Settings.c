// Small XSETTINGS owner for a private Xvfb server. The X resource and
// Fontconfig defaults deliberately disagree with the selection owner.
#include <X11/Xatom.h>
#include <X11/Xlib.h>
#include <stdio.h>
#include <string.h>
#include <unistd.h>

int main(int argc, char **argv) {
    if (argc != 3) return 1;
    Display *d = XOpenDisplay(NULL);
    if (!d) return 1;
    Window root = DefaultRootWindow(d);
    Window owner = XCreateSimpleWindow(d, root, 1, 1, 1, 1, 0, 0, 0);
    const char resources[] = "Xft.rgba:\tnone\nXft.rgba:\tbgr\n";
    XChangeProperty(d, root, XA_RESOURCE_MANAGER, XA_STRING, 8, PropModeReplace,
        (const unsigned char *)resources, (int)strlen(resources));
    if (strcmp(argv[1], "resources")) {
        Atom settings = XInternAtom(d, "_XSETTINGS_SETTINGS", False);
        Atom selection = XInternAtom(d, "_XSETTINGS_S0", False);
        unsigned char bytes[] = {
            'l', 0, 0, 0, 1, 0, 0, 0, 1, 0, 0, 0,
            1, 0, 8, 0, 'X', 'f', 't', '/', 'R', 'G', 'B', 'A',
            1, 0, 0, 0, 4, 0, 0, 0, 'n', 'o', 'n', 'e',
        };
        int size = (int)sizeof(bytes);
        if (!strcmp(argv[1], "truncated")) size -= 2;
        if (!strcmp(argv[1], "numeric")) bytes[0] = LSBFirst;
        XChangeProperty(d, owner, settings, settings, 8, PropModeReplace, bytes, size);
        XSetSelectionOwner(d, selection, owner, CurrentTime);
        if (XGetSelectionOwner(d, selection) != owner) return 1;
    }
    XSync(d, False);
    FILE *ready = fopen(argv[2], "w");
    if (!ready) return 1;
    fclose(ready);
    for (;;) pause();
}
