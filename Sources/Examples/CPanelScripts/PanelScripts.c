// Keep the sample and its checks available on hosts without filesystems.
#include "include/CPanelScripts.h"
#if defined(__clang__)
#pragma clang diagnostic ignored "-Wc23-extensions"
#endif

#define PANEL_FILE(path) #path
#if defined(RUNE_PSBC_ONLY)
#define PANEL_ASSET(path) PANEL_FILE(path.psbc)
#else
#define PANEL_ASSET(path) PANEL_FILE(path)
#endif

static const unsigned char broken_init[] = {
#embed PANEL_ASSET(scripts/broken/init.js)
};
static const unsigned char cycle_a[] = {
#embed PANEL_ASSET(scripts/cycle/a.js)
};
static const unsigned char cycle_b[] = {
#embed PANEL_ASSET(scripts/cycle/b.js)
};
static const unsigned char cycle_init[] = {
#embed PANEL_ASSET(scripts/cycle/init.js)
};
static const unsigned char host_init[] = {
#embed PANEL_ASSET(scripts/host/init.js)
};
static const unsigned char nums_init[] = {
#embed PANEL_ASSET(scripts/nums/init.js)
};
static const unsigned char panel_init[] = {
#embed PANEL_ASSET(scripts/panel/init.js)
};
static const unsigned char panel_rows[] = {
#embed PANEL_ASSET(scripts/panel/rows.js)
};
static const unsigned char panel_showcase[] = {
#embed PANEL_ASSET(scripts/panel/showcase.js)
};
static const unsigned char req_init[] = {
#embed PANEL_ASSET(scripts/req/init.js)
};
static const unsigned char req_views_row[] = {
#embed PANEL_ASSET(scripts/req/views/row.js)
};
static const unsigned char req_views_util[] = {
#embed PANEL_ASSET(scripts/req/views/util.js)
};
static const unsigned char spin_init[] = {
#embed PANEL_ASSET(scripts/spin/init.js)
};

#define ENTRY(group, path, data) {group, path, data, sizeof(data)}
static const RunePanelModule modules[] = {
    ENTRY("broken", "init.js", broken_init),
    ENTRY("cycle", "a.js", cycle_a),
    ENTRY("cycle", "b.js", cycle_b),
    ENTRY("cycle", "init.js", cycle_init),
    ENTRY("host", "init.js", host_init),
    ENTRY("nums", "init.js", nums_init),
    ENTRY("panel", "init.js", panel_init),
    ENTRY("panel", "rows.js", panel_rows),
    ENTRY("panel", "showcase.js", panel_showcase),
    ENTRY("req", "init.js", req_init),
    ENTRY("req", "views/row.js", req_views_row),
    ENTRY("req", "views/util.js", req_views_util),
    ENTRY("spin", "init.js", spin_init),
};

const RunePanelModule *rune_panel_modules(size_t *count) {
    *count = sizeof(modules) / sizeof(modules[0]);
    return modules;
}
