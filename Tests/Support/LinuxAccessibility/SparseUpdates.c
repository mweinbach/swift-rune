/* From the repository root:
   cc -ISources/CRuneLinuxA11y/include Tests/Support/LinuxAccessibility/SparseUpdates.c \
      Sources/CRuneLinuxA11y/Accessibility.c Sources/CRuneLinuxA11y/GLibWake.c \
      $(pkg-config --cflags --libs atk atk-bridge-2.0 atspi-2 dbus-1 pango) -lm -o /tmp/rune-sparse-atk
   dbus-run-session -- /tmp/rune-sparse-atk */
#include "CRuneLinuxA11y.h"
#include <atk/atk.h>
#include <atspi/atspi.h>
#include <dbus/dbus.h>

static void wake(void *context) { (void)context; }
static int bounds_count, showing_count, remove_count;
static gboolean last_showing;
static AtkRectangle last_bounds;

static void bounds_changed(AtkComponent *component, AtkRectangle *rect, gpointer data) {
    (void)component; (void)data;
    last_bounds = *rect;
    ++bounds_count;
}

static void showing_changed(AtkObject *object, const char *name, gboolean showing, gpointer data) {
    (void)object; (void)name; (void)data;
    last_showing = showing;
    ++showing_count;
}

static void removed(AtkObject *parent, guint index, AtkObject *child, gpointer data) {
    (void)parent;
    g_assert_cmpuint(index, ==, 0);
    g_assert_true(child == data);
    ++remove_count;
}

static gboolean has_state(AtkObject *object, AtkStateType state) {
    AtkStateSet *states = atk_object_ref_state_set(object);
    gboolean present = atk_state_set_contains_state(states, state);
    g_object_unref(states);
    return present;
}

static void delivered(void *context, const char *target, int kind, const char *text,
                      double number, int start, int end) {
    (void)text; (void)number; (void)start; (void)end;
    g_assert_cmpstr(target, ==, "copy");
    g_assert_cmpint(kind, ==, RUNE_AX_PRESS);
    ++*(int *)context;
}

/* Open a private reader without modifying the desktop's screen-reader preference. */
static DBusConnection *attach_reader(RuneA11yWindow *w) {
    DBusConnection *session = dbus_bus_get(DBUS_BUS_SESSION, NULL);
    g_assert_nonnull(session);
    DBusMessage *call = dbus_message_new_method_call("org.a11y.Bus", "/org/a11y/bus",
                                                       "org.a11y.Bus", "GetAddress");
    DBusMessage *answer = dbus_connection_send_with_reply_and_block(session, call, 3000, NULL);
    dbus_message_unref(call);
    dbus_connection_unref(session);
    g_assert_nonnull(answer);
    const char *address = NULL;
    g_assert_true(dbus_message_get_args(answer, NULL, DBUS_TYPE_STRING, &address, DBUS_TYPE_INVALID));
    DBusConnection *reader = dbus_connection_open_private(address, NULL);
    dbus_message_unref(answer);
    g_assert_nonnull(reader);
    g_assert_true(dbus_bus_register(reader, NULL));
    call = dbus_message_new_method_call(dbus_bus_get_unique_name(atspi_get_a11y_bus()),
        "/org/a11y/atspi/accessible/root", "org.a11y.atspi.Accessible", "GetRole");
    DBusPendingCall *pending = NULL;
    g_assert_true(dbus_connection_send_with_reply(reader, call, &pending, 3000));
    g_assert_nonnull(pending);
    dbus_message_unref(call);
    dbus_connection_flush(reader);
    gint64 deadline = g_get_monotonic_time() + 3 * G_TIME_SPAN_SECOND;
    while ((!rune_ax_is_active(w) || !dbus_pending_call_get_completed(pending)) &&
           g_get_monotonic_time() < deadline) {
        g_main_context_iteration(NULL, FALSE);
        dbus_connection_read_write_dispatch(reader, 1);
    }
    g_assert_true(dbus_pending_call_get_completed(pending));
    answer = dbus_pending_call_steal_reply(pending);
    g_assert_cmpint(dbus_message_get_type(answer), ==, DBUS_MESSAGE_TYPE_METHOD_RETURN);
    dbus_message_unref(answer);
    dbus_pending_call_unref(pending);
    g_assert_true(rune_ax_is_active(w));
    return reader;
}

static void selected(void *context, const char *target, int kind, const char *text,
                     double number, int start, int end) {
    (void)text; (void)number;
    g_assert_cmpstr(target, ==, "editor");
    g_assert_cmpint(kind, ==, RUNE_AX_SELECT_TEXT);
    g_assert_cmpint(start, ==, 65539);
    g_assert_cmpint(end, ==, 65537);
    ++*(int *)context;
}

static void check_long_text(RuneA11yWindow *w, AtkObject *frame) {
    int count = 0;
    GString *value = g_string_sized_new(66000);
    for (int i = 0; i < 65536; ++i) g_string_append_c(value, 'a');
    g_string_append(value, "é 🦀");
    RuneA11yProperties p = {.width = 160, .height = 36, .actions = RUNE_AX_SELECT_TEXT,
                            .state = RUNE_AX_READ_ONLY, .anchor = 65539, .caret = 65537};
    rune_ax_node(w, "editor", NULL, 0, "editor", "textbox", "Note", NULL, value->str, NULL, p);
    AtkObject *field = atk_object_ref_accessible_child(frame, 0);
    g_assert_true(ATK_IS_TEXT(field));
    g_assert_false(ATK_IS_EDITABLE_TEXT(field));
    AtkText *editor = ATK_TEXT(field);
    g_assert_cmpint(atk_text_get_character_count(editor), ==, 65539);
    g_assert_cmpint(atk_text_get_caret_offset(editor), ==, 65537);
    int low = 0, high = 0;
    const int32_t spelling[] = {7, 14, 65536, 65537};
    rune_ax_text_spelling(w, "editor", spelling, 2);
    AtkAttributeSet *attributes = atk_text_get_run_attributes(editor, 65536, &low, &high);
    g_assert_nonnull(attributes);
    g_assert_cmpstr(((AtkAttribute *)attributes->data)->name, ==, "invalid");
    g_assert_cmpstr(((AtkAttribute *)attributes->data)->value, ==, "spelling");
    g_assert_cmpint(low, ==, 65536);
    g_assert_cmpint(high, ==, 65537);
    atk_attribute_set_free(attributes);
    g_assert_null(atk_text_get_run_attributes(editor, 40, &low, &high));
    g_assert_cmpint(low, ==, 14);
    g_assert_cmpint(high, ==, 65536);
    g_assert_null(atk_text_get_run_attributes(editor, 65539, &low, &high));
    g_assert_cmpint(low, ==, 65537);
    g_assert_cmpint(high, ==, 65539);
    rune_ax_text_spelling(w, "editor", NULL, 0);
    g_assert_null(atk_text_get_run_attributes(editor, 7, &low, &high));
    g_assert_cmpint(low, ==, 0);
    g_assert_cmpint(high, ==, 65539);
    char *selection = atk_text_get_selection(editor, 0, &low, &high);
    g_assert_cmpstr(selection, ==, " 🦀");
    g_free(selection);
    g_assert_cmpint(low, ==, 65537);
    g_assert_cmpint(high, ==, 65539);
    g_assert_false(atk_text_set_selection(editor, 0, 65540, 1));
    g_assert_true(atk_text_set_selection(editor, 0, 65539, 65537));
    rune_ax_take_requests(w, selected, &count);
    g_assert_cmpint(count, ==, 1);
    g_assert_true(atk_text_set_selection(editor, 0, 65539, 65537));
    p.anchor = p.caret = 0;
    rune_ax_node(w, "editor", NULL, 0, "editor", "textbox", "Note", NULL, "Short", NULL, p);
    rune_ax_take_requests(w, selected, &count);
    g_assert_cmpint(count, ==, 1);
    g_object_unref(field);
    rune_ax_remove(w, "editor");
    g_string_free(value, TRUE);
}

static void check_action_lifetime(RuneA11yWindow *w, AtkObject *frame) {
    DBusConnection *reader = attach_reader(w);
    int count = 0;
    RuneA11yProperties p = {.width = 60, .height = 20, .actions = RUNE_AX_PRESS | RUNE_AX_FOCUS};
    rune_ax_node(w, "copy", NULL, 0, "copy", "button", "Copy", NULL, NULL, NULL, p);
    AtkObject *button = atk_object_ref_accessible_child(frame, 0);
    g_assert_true(atk_action_do_action(ATK_ACTION(button), 0));
    rune_ax_node(w, "copy", NULL, 0, "copy", "button", "Copy code", NULL, NULL, NULL, p);
    rune_ax_take_requests(w, delivered, &count);
    g_assert_cmpint(count, ==, 1);

    g_assert_true(atk_action_do_action(ATK_ACTION(button), 0));
    p.actions = RUNE_AX_FOCUS;
    rune_ax_node(w, "copy", NULL, 0, "copy", "button", "Copy code", NULL, NULL, NULL, p);
    rune_ax_take_requests(w, delivered, &count);
    g_assert_cmpint(count, ==, 1);

    p.actions |= RUNE_AX_PRESS;
    rune_ax_node(w, "copy", NULL, 0, "copy", "button", "Copy code", NULL, NULL, NULL, p);
    g_assert_true(atk_action_do_action(ATK_ACTION(button), 0));
    rune_ax_remove(w, "copy");
    rune_ax_node(w, "copy", NULL, 0, "copy", "button", "Replacement", NULL, NULL, NULL, p);
    g_assert_false(atk_action_do_action(ATK_ACTION(button), 0));
    g_object_unref(button);
    rune_ax_take_requests(w, delivered, &count);
    g_assert_cmpint(count, ==, 1);

    button = atk_object_ref_accessible_child(frame, 0);
    g_assert_true(atk_action_do_action(ATK_ACTION(button), 0));
    rune_ax_visible(w, 0);
    rune_ax_visible(w, 1);
    rune_ax_take_requests(w, delivered, &count);
    g_assert_cmpint(count, ==, 1);
    rune_ax_remove(w, "copy");
    g_object_unref(button);
    check_long_text(w, frame);
    dbus_connection_close(reader);
    dbus_connection_unref(reader);
}

int main(void) {
    RuneA11yWindow *w = rune_ax_open_overlay("Sparse ATK", 1, wake, NULL);
    g_assert_nonnull(w);
    rune_ax_begin(w, "Sparse ATK", 100, 200, 300, 400, 1);
    RuneA11yProperties p = {.width = 20, .height = 30, .state = RUNE_AX_FOCUSABLE | RUNE_AX_FOCUSED};
    rune_ax_node(w, "field", NULL, 0, "field", "textbox", "Field", NULL, "hello", NULL, p);
    rune_ax_node(w, "stale", NULL, 1, "stale", "group", NULL, NULL, NULL, NULL, p);
    rune_ax_end(w);
    AtkObject *frame = atk_object_ref_accessible_child(atk_get_root(), 0);
    AtkObject *field = atk_object_ref_accessible_child(frame, 0);
    AtkObject *stale = atk_object_ref_accessible_child(frame, 1);
    g_signal_connect(field, "bounds-changed", G_CALLBACK(bounds_changed), NULL);
    g_signal_connect(field, "state-change::showing", G_CALLBACK(showing_changed), NULL);

    rune_ax_begin(w, "Sparse ATK", 100, 200, 300, 400, 1);
    rune_ax_geometry(w, "field", 4, 7, 24, 31, 1);
    rune_ax_geometry(w, "field", 4, 7, 24, 31, 1);
    g_assert_cmpint(bounds_count, ==, 1);
    g_assert_cmpint(last_bounds.x, ==, 104); g_assert_cmpint(last_bounds.y, ==, 207);
    g_assert_cmpint(last_bounds.width, ==, 24); g_assert_cmpint(last_bounds.height, ==, 31);
    g_assert_cmpint(showing_count, ==, 1); g_assert_false(last_showing);
    g_assert_false(has_state(field, ATK_STATE_SHOWING)); g_assert_true(has_state(field, ATK_STATE_FOCUSED));
    g_assert_cmpstr(atk_object_get_name(field), ==, "Field");
    g_autofree char *text = atk_text_get_text(ATK_TEXT(field), 0, -1);
    g_assert_cmpstr(text, ==, "hello");
    rune_ax_end(w);
    g_assert_true(has_state(stale, ATK_STATE_DEFUNCT));
    g_assert_cmpint(atk_object_get_n_accessible_children(frame), ==, 1);

    rune_ax_geometry(w, "field", 4, 7, 24, 31, 0);
    g_assert_cmpint(showing_count, ==, 2); g_assert_true(last_showing);
    g_assert_cmpint(bounds_count, ==, 1);
    g_signal_connect(frame, "children-changed::remove", G_CALLBACK(removed), field);
    rune_ax_remove(w, "field"); rune_ax_remove(w, "field");
    rune_ax_geometry(w, "field", 0, 0, 0, 0, 1);
    g_assert_cmpint(remove_count, ==, 1); g_assert_cmpint(bounds_count, ==, 1);
    g_assert_null(atk_object_get_parent(field)); g_assert_true(has_state(field, ATK_STATE_DEFUNCT));
    g_signal_handlers_disconnect_by_func(frame, G_CALLBACK(removed), field);
    check_action_lifetime(w, frame);

    static const struct { const char *name; AtkRole role; } roles[] = {
        {"document", ATK_ROLE_DOCUMENT_FRAME}, {"canvas", ATK_ROLE_CANVAS}, {"window", ATK_ROLE_WINDOW},
        {"meter", ATK_ROLE_LEVEL_BAR}, {"timer", ATK_ROLE_TIMER}, {"paragraph", ATK_ROLE_PARAGRAPH},
        {"rowgroup", ATK_ROLE_GROUPING}, {"tabpanel", ATK_ROLE_PANEL}, {"description-list", ATK_ROLE_DESCRIPTION_LIST},
        {"term", ATK_ROLE_DESCRIPTION_TERM}, {"definition", ATK_ROLE_DESCRIPTION_VALUE},
        {"scroll-bar", ATK_ROLE_SCROLL_BAR}, {"log", ATK_ROLE_LOG}
    };
    for (guint i = 0; i < G_N_ELEMENTS(roles); ++i) {
        rune_ax_node(w, "role", NULL, 0, "role", roles[i].name, "Content", NULL, NULL, NULL, p);
        AtkObject *item = atk_object_ref_accessible_child(frame, 0);
        g_assert_nonnull(item);
        g_assert_cmpint(atk_object_get_role(item), ==, roles[i].role);
        g_object_unref(item);
    }
    rune_ax_remove(w, "role");

    rune_ax_node(w, "old", NULL, 0, "old", "group", NULL, NULL, NULL, NULL, p);
    AtkObject *old = atk_object_ref_accessible_child(frame, 0);
    rune_ax_begin(w, "Sparse ATK", 100, 200, 300, 400, 1);
    rune_ax_node(w, "new", NULL, 1, "new", "group", NULL, NULL, NULL, NULL, p);
    AtkObject *fresh = atk_object_ref_accessible_child(frame, 1);
    rune_ax_close(w);
    g_assert_true(has_state(old, ATK_STATE_DEFUNCT)); g_assert_true(has_state(fresh, ATK_STATE_DEFUNCT));
    g_assert_null(atk_object_get_parent(old)); g_assert_null(atk_object_get_parent(fresh));
    g_object_unref(old); g_object_unref(fresh); g_object_unref(stale); g_object_unref(field); g_object_unref(frame);
    g_print("PASS sparse ATK bounds, visibility, identity, action lifetime, long text, removal, snapshot sweep, and close\n");
    return 0;
}
