#pragma once
#include <stddef.h>

typedef struct RuneLinuxApplicationBus RuneLinuxApplicationBus;
// Called on the service thread. Strings belong to the message for this call.
typedef void (*RuneLinuxApplicationOpen)(const char *const *uris, size_t count, const char *token);

// Own the session name only if immediately available. These are deliberately
// separate from the socket which decides which launch is the primary one.
RuneLinuxApplicationBus *rune_linux_application_serve(const char *name, const char *path,
                                                      RuneLinuxApplicationOpen receive);
void rune_linux_application_release(RuneLinuxApplicationBus *bus);
