#pragma once
#include "CRuneLinux.h"
#include <gio/gio.h>

#define RUNE_DBUSMENU "com.canonical.dbusmenu"
#define RUNE_APP_REGISTRAR "com.canonical.AppMenu.Registrar"
#define RUNE_APP_REGISTRAR_PATH "/com/canonical/AppMenu/Registrar"

// Window system handles never leave the SDL thread.
typedef struct RuneMenuTarget RuneMenuTarget;
RuneMenuTarget *rune_menu_target_create(RuneLinuxNativeHandles handles);
bool rune_menu_target_set(RuneMenuTarget *target, const char *service, const char *path);
void rune_menu_target_clear(RuneMenuTarget *target);
void rune_menu_target_destroy(RuneMenuTarget *target);

// All D-Bus calls run on the session worker. The current immutable snapshot
// includes the Swift action revision, independent of the wire revision.
typedef struct {
    RuneLinuxMenuTree *tree;
    RuneLinuxMenu *menu;
} RuneMenuObject;

extern const GDBusInterfaceVTable rune_menu_methods;
extern const char rune_menu_xml[];

void rune_menu_clicked(RuneLinuxMenu *menu, RuneLinuxMenuAction action);
void rune_menu_tree_free(RuneLinuxMenuTree *tree);
void rune_menu_emit_delta(GDBusConnection *connection, const char *path, RuneLinuxMenuTree *old,
                          RuneLinuxMenuTree *next);
