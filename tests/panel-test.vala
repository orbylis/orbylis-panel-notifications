// The indicator and its popover, fed by a stand-in notification server on a bus of the test's own. Run by
// run-digest.sh, which starts the stand-in model service and puts the settings schemas in place.
using Notifications;

[CCode (cname = "g_assert_cmpint", cheader_filename = "glib.h")]
extern void assert_cmpint64 (int64 n1, CompareOperator cmp, int64 n2);

/* ---- The services around the panel ---- */

[DBus (name = "org.freedesktop.Notifications")]
public class FakeServer : Object {
    public signal void notification_closed (uint32 id, uint32 reason);
    private uint32 last = 0;

    public uint32 notify (string app, uint32 replaces, string icon, string summary, string body, string[] actions,
                          HashTable<string, Variant> hints, int timeout) throws Error {
        return replaces != 0 ? replaces : ++last;
    }

    public void close_notification (uint32 id) throws Error {}
}

[DBus (name = "org.freedesktop.UPower")]
public class FakePower : Object {
    public bool on_battery { get; set; default = false; }
}

// Granite asks it where the person's account is, to follow the desktop's style
[DBus (name = "org.freedesktop.Accounts")]
public class FakeAccounts : Object {
    public ObjectPath find_user_by_name (string name) throws Error {
        return new ObjectPath ("/org/freedesktop/Accounts/User1000");
    }
    public ObjectPath find_user_by_id (int64 id) throws Error {
        return new ObjectPath ("/org/freedesktop/Accounts/User1000");
    }
}

string root;
TestDBus test_bus;
DBusConnection server_connection;
DBusConnection client;
FakeServer server;
SimpleActionGroup server_actions;
string[] activated;

Gtk.Application app;
Wingpanel.Indicator indicator;
Gtk.Window window;
Gtk.Widget icon;
Gtk.Widget popover;
int closes = 0;

delegate bool Condition ();

void until (Condition done, string what) {
    var deadline = get_monotonic_time () + 10 * TimeSpan.SECOND;
    while (!done ()) {
        if (get_monotonic_time () >= deadline) {
            Test.message ("timed out: %s", what);
        }
        assert_cmpint64 (get_monotonic_time (), CompareOperator.LT, deadline);
        if (!MainContext.default ().iteration (false)) {
            Thread.usleep (2000);
        }
    }
}

void pause_for (uint ms) {
    var end = get_monotonic_time () + ms * (int64) 1000;
    until (() => get_monotonic_time () >= end, "time to pass");
}

void walk (Gtk.Widget widget, Type type, GenericArray<Gtk.Widget> found) {
    if (widget.get_type ().is_a (type)) {
        found.add (widget);
    }
    for (var child = widget.get_first_child (); child != null; child = child.get_next_sibling ()) {
        walk (child, type, found);
    }
}

GenericArray<Gtk.Widget> find_all (Gtk.Widget from, Type type) {
    var found = new GenericArray<Gtk.Widget> ();
    walk (from, type, found);
    return found;
}

// The notifications on show, in order. A dismissed one stays until the list lets go of it
GenericArray<Gtk.Widget> items () {
    var found = new GenericArray<Gtk.Widget> ();
    var all_of_them = find_all (popover, typeof (ListItem)); // held while its data is walked
    foreach (unowned var item in all_of_them.data) {
        if (item.get_mapped ()) {
            found.add (item);
        }
    }
    return found;
}

bool shows (Gtk.Widget from, string text) {
    var all_of_them = find_all (from, typeof (Gtk.Label)); // held while its data is walked
    foreach (unowned var widget in all_of_them.data) {
        if (((Gtk.Label) widget).label == text && widget.get_mapped ()) {
            return true;
        }
    }
    return false;
}

ListItem? item_titled (string title) {
    var all_of_them = items (); // held while its data is walked
    foreach (unowned var item in all_of_them.data) {
        if (((ListItem) item).notification.summary == title) {
            return (ListItem) item;
        }
    }
    return null;
}

Gtk.Button? button_labelled (Gtk.Widget from, string label) {
    var all_of_them = find_all (from, typeof (Gtk.Button)); // held while its data is walked
    foreach (unowned var widget in all_of_them.data) {
        if (((Gtk.Button) widget).label == label) {
            return (Gtk.Button) widget;
        }
    }
    return null;
}

Gtk.Button? button_with_icon (Gtk.Widget from, string name) {
    var all_of_them = find_all (from, typeof (Gtk.Button)); // held while its data is walked
    foreach (unowned var widget in all_of_them.data) {
        if (((Gtk.Button) widget).icon_name == name) {
            return (Gtk.Button) widget;
        }
    }
    return null;
}

Wingpanel.PopoverMenuItem menu_item (string text) {
    var found = find_all (popover, typeof (Wingpanel.PopoverMenuItem));
    for (var i = 0; i < found.length; i++) {
        if (shows (found[i], text)) {
            return (Wingpanel.PopoverMenuItem) found[i];
        }
    }
    assert_not_reached ();
}

string state () {
    return ((NotificationsIndicator.Symbol) icon).state;
}

/* ---- Sending, as an application does ---- */

uint32 post_notification (string app_id, string title, string body = "", string[] actions = {},
             HashTable<string, Variant>? extra = null, uint32 replaces = 0, string app_name = "Test") {
    var hints = new VariantBuilder (new VariantType ("a{sv}"));
    if (app_id != "") {
        hints.add ("{sv}", "desktop-entry", new Variant.string (app_id));
    }
    if (extra != null) {
        extra.foreach ((key, value) => hints.add ("{sv}", key, value));
    }
    uint32 id = 0;
    var done = false;
    client.call.begin (
        "org.freedesktop.Notifications", "/org/freedesktop/Notifications", "org.freedesktop.Notifications", "Notify",
        new Variant ("(susss^asa{sv}i)", app_name, replaces, "", title, body, actions, hints, -1),
        null, DBusCallFlags.NONE, -1, null, (object, result) => {
            try {
                client.call.end (result).get ("(u)", out id);
            } catch (Error e) {
                assert_no_error (e);
            }
            done = true;
        });
    until (() => done, "the server");
    return id;
}

// What the next login would be shown, newest first
string saved_titles () {
    var store = new Store ();
    Notifications.Notification[]? found = null;
    store.load.begin (new Store.Cursor (), 10000, (object, result) => {
        try {
            found = store.load.end (result);
        } catch (Error e) {
            assert_no_error (e);
        }
    });
    until (() => found != null, "the history");
    var titles = new StringBuilder ();
    foreach (unowned var notification in found) {
        titles.append_printf ("%s;", notification.summary);
    }
    return titles.str;
}

Variant setting (string key) {
    return new Settings ("org.orbylis.panel.notifications").get_value (key);
}

/* ---- The panel ---- */

void build_panel () {
    if (indicator != null) {
        return;
    }
    indicator = get_indicator (Module.open (null, ModuleFlags.LAZY), Wingpanel.ServerType.SESSION);
    indicator.close.connect (() => closes++);
    icon = indicator.get_display_widget ();
    popover = indicator.get_widget ();
    var box = new Gtk.Box (VERTICAL, 0);
    box.append (icon);
    box.append (popover);
    window = new Gtk.Window () { child = box, application = app, default_height = 900 };
    window.present ();
    pause_for (500); // the monitor becomes one, and the model service says AI is on
}

void set_up (void* fixture) {
    build_panel ();
    activated = {};
    closes = 0;
}

void tear_down (void* fixture) {
    // Also called as a case is freed, which where only other cases ran is one that never did
    if (popover == null) {
        return;
    }
    popover.activate_action (Wingpanel.Indicator.MESSAGES + ".clear-all", null);
    foreach (unowned var key in new string[] { "summaries", "headers" }) {
        new Settings ("org.orbylis.panel.notifications").reset (key);
    }
    new Settings ("org.orbylis.notifications").reset ("do-not-disturb");
    until (() => items ().length == 0, "an empty list");
}

void test_empty (void* fixture) {
    assert_null (get_indicator (Module.open (null, ModuleFlags.LAZY), Wingpanel.ServerType.GREETER));
    assert_cmpstr (indicator.code_name, CompareOperator.EQ, Wingpanel.Indicator.MESSAGES);
    assert_true (indicator.get_display_widget () == icon);
    assert_true (indicator.get_widget () == popover);
    assert_true (shows (popover, "No Notifications"));
}

void test_received (void* fixture) {
    var id = post_notification ("mail", "Invoice due", "Pay by Friday.\n  Thanks & <regards>", { "default", "", "reply", "Reply", "x", " " });
    Test.expect_message ("org.orbylis.panel.notifications", LogLevelFlags.LEVEL_WARNING, "*sent without label*");
    until (() => items ().length == 1, "the notification");
    Test.assert_expected_messages ();
    var item = item_titled ("Invoice due");
    assert_cmpuint (item.notification.server_id, CompareOperator.EQ, id);
    assert_true (shows (item, "Invoice due"));
    // Markup from the sender is shown as text, but for the few tags allowed; later lines are joined up
    assert_true (shows (item, "Pay by Friday.\nThanks &amp; &lt;regards>"));
    assert_nonnull (button_labelled (item, "Reply"));
    assert_true (shows (popover, "Mail"));
    assert_cmpstr (state (), CompareOperator.EQ, NotificationsIndicator.SymbolState.ACTIVE);
    assert_true ("1 notification" in icon.tooltip_markup);
    assert_true ("Super + M" in icon.tooltip_markup);
    assert_true (setting ("headers").lookup_value ("mail.desktop", VariantType.BOOLEAN) != null);
    until (() => "Invoice due;" in saved_titles (), "the saved list");

    post_notification ("chat", "Dana");
    until (() => items ().length == 2, "the second");
    // Without a body the app's name heads it and the title is the text
    assert_true (shows (item_titled ("Dana"), "Chat"));
    assert_true (shows (item_titled ("Dana"), "Dana"));
    assert_true ("2 notifications from 2 apps" in icon.tooltip_markup);
    // The app heard from last is first
    assert_cmpstr (((ListItem) items ()[0]).notification.summary, CompareOperator.EQ, "Dana");
}

void test_not_kept (void* fixture) {
    var hints = new HashTable<string, Variant> (str_hash, str_equal);
    hints["transient"] = true;
    post_notification ("mail", "Passing", "", {}, hints);
    hints = new HashTable<string, Variant> (str_hash, str_equal);
    hints["x-canonical-private-synchronous"] = "volume";
    post_notification ("mail", "Volume", "", {}, hints);
    post_notification ("", "Network", "", {}, null, 0, "NetworkManager");
    new Settings.with_path ("org.orbylis.notifications.applications",
                            "/org/orbylis/notifications/applications/chat/").set_boolean ("remember", false);
    post_notification ("chat", "Forgotten");
    post_notification ("mail", "Kept");
    until (() => item_titled ("Kept") != null, "the one to keep");
    pause_for (200);
    assert_cmpuint (items ().length, CompareOperator.EQ, 1);
    new Settings.with_path ("org.orbylis.notifications.applications",
                            "/org/orbylis/notifications/applications/chat/").reset ("remember");
}

void test_closed_by_the_server (void* fixture) {
    var first = post_notification ("mail", "First");
    post_notification ("chat", "Second");
    until (() => items ().length == 2, "both");
    // Replacing one leaves one
    post_notification ("mail", "First again", "", {}, null, first);
    until (() => item_titled ("First again") != null && item_titled ("First") == null, "the replacement");

    server.notification_closed (first, 1);
    until (() => item_titled ("First again") == null, "the closed one to go");
    assert_cmpuint (items ().length, CompareOperator.EQ, 1);
    assert_false ("First again" in setting ("headers").print (false));
    assert_true (setting ("headers").lookup_value ("mail.desktop", VariantType.BOOLEAN) == null);
}

void test_dismissed (void* fixture) {
    var id = post_notification ("mail", "Unwanted");
    until (() => items ().length == 1, "it");
    button_with_icon (item_titled ("Unwanted"), "window-close-symbolic").clicked ();
    until (() => items ().length == 0, "it to go");
    until (() => activated.length == 1, "the server to be told");
    assert_cmpstr (activated[0], CompareOperator.EQ, "close [uint32 %u]".printf (id));
}

void test_opened (void* fixture) {
    var id = post_notification ("mail", "Open me", "body", { "default", "", "reply", "Reply" });
    until (() => items ().length == 1, "it");
    button_labelled (item_titled ("Open me"), "Reply").clicked ();
    until (() => "%u.reply".printf (id) in activated, "the reply action");

    var list = (Gtk.ListView) find_all (popover, typeof (Gtk.ListView))[0];
    list.activate (0);
    until (() => "%u.default".printf (id) in activated, "the default action");
    assert_cmpint (closes, CompareOperator.EQ, 1);

    // One the server has let go of opens its app instead
    post_notification ("mail", "Old", "body");
    until (() => items ().length == 2, "another");
    item_titled ("Old").notification.server_id = 0;
    until (() => items ().length == 1, "the stale one to go");
    post_notification ("mail", "Launch", "body");
    until (() => items ().length == 2, "a third");
    list.activate (0);
    until (() => FileUtils.test (Path.build_filename (root, "launched"), FileTest.EXISTS), "the app");
    assert_cmpint (closes, CompareOperator.EQ, 2);
}

void test_clearing (void* fixture) {
    post_notification ("mail", "One");
    post_notification ("mail", "Two");
    post_notification ("chat", "Three");
    until (() => items ().length == 3, "all three");

    // The broom beside the app's name
    var headers = find_all (popover, typeof (ListHeader));
    Gtk.Widget? mail = null;
    foreach (unowned var header in headers.data) {
        if (((ListHeader) header).app_id == "mail.desktop" && header.get_mapped ()) {
            mail = header;
        }
    }
    assert_nonnull (mail);
    var broom = (Gtk.Button) find_all (mail, typeof (Gtk.Button))[1];
    assert_cmpstr (broom.tooltip_text, CompareOperator.EQ, "Clear all Mail notifications");
    broom.clicked ();
    until (() => items ().length == 1, "mail to go");
    assert_nonnull (item_titled ("Three"));
    assert_true (setting ("headers").lookup_value ("mail.desktop", VariantType.BOOLEAN) == null);

    menu_item ("Clear All Notifications").clicked ();
    until (() => items ().length == 0, "the rest to go");
    assert_cmpint (closes, CompareOperator.EQ, 1);
    assert_true (shows (popover, "No Notifications"));
    assert_false (menu_item ("Clear All Notifications").sensitive);
    assert_cmpstr (saved_titles (), CompareOperator.EQ, "");
    assert_cmpstr (state (), CompareOperator.EQ, NotificationsIndicator.SymbolState.NORMAL);
    assert_true ("No notifications" in icon.tooltip_markup);
}

void test_collapsing (void* fixture) {
    post_notification ("mail", "Hidden soon");
    until (() => items ().length == 1, "it");
    var header = find_all (popover, typeof (ListHeader))[0];
    var expander = (Gtk.ToggleButton) find_all (header, typeof (Gtk.ToggleButton))[0];
    var item = items ()[0];
    var revealer = (Gtk.Revealer) item.get_first_child ();
    assert_true (revealer.reveal_child);

    expander.active = false;
    until (() => !revealer.reveal_child, "it to hide");
    assert_false (setting ("headers").lookup_value ("mail.desktop", VariantType.BOOLEAN).get_boolean ());
    expander.active = true;
    until (() => revealer.reveal_child, "it to show");
}

void test_do_not_disturb (void* fixture) {
    var settings = new Settings ("org.orbylis.notifications");
    assert_true ("Middle-click to enable Do Not Disturb" in icon.tooltip_markup
                 || state () == NotificationsIndicator.SymbolState.NORMAL);
    var controllers = icon.observe_controllers ();
    var clicked = false;
    for (uint i = 0; i < controllers.get_n_items (); i++) {
        var click = controllers.get_item (i) as Gtk.GestureClick;
        if (click != null && click.button == Gdk.BUTTON_MIDDLE) {
            click.pressed (1, 0, 0);
            clicked = true;
        }
    }
    assert_true (clicked);
    assert_true (settings.get_boolean ("do-not-disturb"));
    until (() => state () == NotificationsIndicator.SymbolState.DISABLED, "the slash");
    assert_true ("Middle-click to disable Do Not Disturb" in icon.tooltip_markup);
    settings.set_boolean ("do-not-disturb", false);
    until (() => state () == NotificationsIndicator.SymbolState.NORMAL, "the bell");

    var symbol = (NotificationsIndicator.Symbol) icon;
    Test.expect_message ("org.orbylis.panel.notifications", LogLevelFlags.LEVEL_WARNING, "*undefined state*");
    symbol.state = "no such state";
    Test.assert_expected_messages ();
    Test.expect_message ("org.orbylis.panel.notifications", LogLevelFlags.LEVEL_WARNING, "*undefined state*");
    symbol.state_index = 99;
    Test.assert_expected_messages ();
    assert_cmpstr (symbol.state, CompareOperator.EQ, NotificationsIndicator.SymbolState.NORMAL);
    assert_cmpint (symbol.pixel_size, CompareOperator.EQ, 24);
}

void test_summary (void* fixture) {
    var id = post_notification ("mail", "Invoice due", "Pay by Friday", { "default", "" });
    until (() => items ().length == 1, "it");
    var summary = find_all (popover, typeof (SummaryView))[0];
    assert_false (summary.visible);

    new Settings ("org.orbylis.panel.notifications").set_boolean ("summaries", true);
    indicator.opened ();
    until (() => summary.visible && shows (summary, "The rest can wait."), "the summary");
    assert_nonnull (button_with_icon (summary, "go-next-symbolic"));
    assert_true (shows (summary, "Invoice due"));
    assert_true (shows (summary, "The rest can wait."));
    button_with_icon (summary, "go-next-symbolic").clicked ();
    until (() => "%u.default".printf (id) in activated, "the notification to open");
    indicator.closed ();

    new Settings ("org.orbylis.panel.notifications").set_boolean ("summaries", false);
    until (() => !summary.visible, "no summary");
}

// Nothing is dropped from the history for being one of many
int gate_freed;

void note_freed (Object written) {
    AtomicInt.set (ref gate_freed, 1);
}

// An application that sends all day keeps only its newest hundred, in the list and in the history
void test_capped (void* fixture) {
    post_notification ("mail", "Message 0");
    var list = (Gtk.ListView) find_all (popover, typeof (Gtk.ListView))[0];
    until (() => list.model.get_n_items () == 1, "the first");
    gate_freed = 0;
    ((Object) list.model.get_item (0)).weak_ref (note_freed);
    for (var i = 1; i < 103; i++) {
        post_notification ("mail", "Message %d".printf (i));
    }
    post_notification ("chat", "Another app's");
    until (() => "Another app's;" in saved_titles (), "the history");
    until (() => "101 notifications from 2 apps" in icon.tooltip_markup, "the newest hundred");
    var titles = ";" + saved_titles ();
    assert_false (";Message 2;" in titles);
    assert_true (";Message 3;" in titles);
    assert_cmpint (titles.split (";Message ").length - 1, CompareOperator.EQ, 100);
    until (() => AtomicInt.get (ref gate_freed) == 1, "a dropped one to be freed");
}

// An application's notifications go in one change to the list, not one each
void test_clear_app_batched (void* fixture) {
    post_notification ("chat", "Stays");
    for (var i = 0; i < 5; i++) {
        post_notification ("mail", "Goes %d".printf (i));
    }
    var list = (Gtk.ListView) find_all (popover, typeof (Gtk.ListView))[0];
    until (() => list.model.get_n_items () == 6, "all six");
    var changes = 0;
    var handler = list.model.items_changed.connect (() => changes++);
    popover.activate_action (Wingpanel.Indicator.MESSAGES + ".clear-app", "s", "mail.desktop");
    until (() => list.model.get_n_items () == 1, "mail to go");
    pause_for (100);
    list.model.disconnect (handler);
    assert_cmpint (changes, CompareOperator.EQ, 1);
}

Notifications.Notification saved_like (string title, string image = "") {
    return new Notifications.Notification ("x", "Mail", "mail-unread", title, "body", image, { "reply", "Reply" },
                                           "mail.desktop", 1, 0, ":1.1", false);
}

// A row and a header that are let go of are freed
void test_row_freed (void* fixture) {
    var item = new ListItem ();
    var gone = false;
    item.weak_ref (() => gone = true);
    var frame = new Gtk.Window () { child = item, application = app };
    item.bind (saved_like ("Freed"));
    frame.present ();
    pause_for (100);
    item.unbind ();
    frame.child = null;
    frame.destroy ();
    item = null;
    until (() => gone, "the row to be freed");
}

void test_header_freed (void* fixture) {
    var header = new ListHeader ();
    var gone = false;
    header.weak_ref (() => gone = true);
    header = null;
    until (() => gone, "the header to be freed");
}

// The picture is read and shrunk away from the main loop
void test_row_image (void* fixture) {
    var path = Path.build_filename (root, "photo.png");
    var photo = new Gdk.Pixbuf (RGB, false, 8, 512, 256);
    photo.fill (0x336699ff);
    try {
        photo.save (path, "png");
    } catch (Error e) {
        assert_no_error (e);
    }
    var item = new ListItem ();
    var frame = new Gtk.Window () { child = item, application = app };
    item.bind (saved_like ("Photo", path));
    var images = find_all (item, typeof (Gtk.Image));
    Gtk.Image? picture = null;
    foreach (unowned var image in images.data) {
        if (((Gtk.Image) image).pixel_size == 48) {
            picture = (Gtk.Image) image;
        }
    }
    assert_false (picture.gicon is FileIcon);
    assert_null (picture.paintable);
    frame.present ();
    until (() => picture.paintable is Gdk.Texture, "the picture");
    assert_cmpint (((Gdk.Texture) picture.paintable).width, CompareOperator.LE, 96);
    item.unbind ();
    frame.destroy ();
}

// Arriving with a large image, a notification does not have it compressed there and then
void test_image_not_encoded_at_once (void* fixture) {
    var pixels = new uint8[800 * 400 * 3];
    var hints = new VariantBuilder (new VariantType ("a{sv}"));
    hints.add ("{sv}", "image-data", new Variant.tuple ({
        new Variant.int32 (800), new Variant.int32 (400), new Variant.int32 (800 * 3), new Variant.boolean (false),
        new Variant.int32 (8), new Variant.int32 (3),
        new Variant.from_bytes (new VariantType ("ay"), new Bytes (pixels), true)
    }));
    var call = new DBusMessage.method_call ("org.freedesktop.Notifications", "/org/freedesktop/Notifications",
                                            "org.freedesktop.Notifications", "Notify");
    call.set_body (new Variant ("(susss^asa{sv}i)", "Mail", 0u, "", "Holiday", "", new string[] {}, hints, -1));
    try {
        call.set_sender (":1.5");
        var notification = new Notifications.Notification.from_message (call, 1);
        assert_cmpstr (notification.image_path, CompareOperator.EQ, "");
    } catch (Error e) {
        assert_no_error (e);
    }
}

bool shows_any (Gtk.Widget from, string text) {
    var all_of_them = find_all (from, typeof (Gtk.Label)); // held while its data is walked
    foreach (unowned var widget in all_of_them.data) {
        if (((Gtk.Label) widget).label == text) {
            return true;
        }
    }
    return false;
}

// With the panel closed the summary is only noted; its lines are made when it is shown
void test_summary_closed (void* fixture) {
    var store = new ListStore (typeof (Notifications.Notification));
    var settings = new Settings ("org.orbylis.panel.notifications");
    settings.set_boolean ("summaries", true);
    var digest = new Digest (store, settings);
    digest.debounce_ms = 100;
    var view = new SummaryView (digest);
    digest.available = true;
    store.append (saved_like ("Waiting"));
    until (() => digest.rows.length > 0 && !digest.updating, "a summary");
    assert_false (shows_any (view, "Waiting"));
    var frame = new Gtk.Window () { child = view, application = app };
    frame.present ();
    until (() => shows (view, "Waiting"), "the summary to be shown");
    frame.destroy ();
    settings.reset ("summaries");
    digest.available = false;
}

// One that came after a notification with a picture is not put before it while the picture is written
void test_picture_keeps_order (void* fixture) {
    var pixels = new uint8[2000 * 1000 * 3];
    var hints = new HashTable<string, Variant> (str_hash, str_equal);
    hints["image-data"] = new Variant.tuple ({
        new Variant.int32 (2000), new Variant.int32 (1000), new Variant.int32 (2000 * 3), new Variant.boolean (false),
        new Variant.int32 (8), new Variant.int32 (3),
        new Variant.from_bytes (new VariantType ("ay"), new Bytes (pixels), true)
    });
    post_notification ("mail", "Picture", "", {}, hints);
    post_notification ("mail", "After it");
    until (() => items ().length == 2, "both");
    assert_cmpstr (saved_titles (), CompareOperator.EQ, "After it;Picture;");
}

/* ---- Clearing while a picture is being written ---- */

Mutex gate_mutex;
Cond gate_cond;
int gate_calls;
int gate_released;

// On the writing thread: the nth write waits until n have been let through
void gate (Notifications.Notification written) {
    written.weak_ref (note_freed);
    gate_mutex.lock ();
    var ticket = ++gate_calls;
    while (gate_released < ticket) {
        gate_cond.wait (gate_mutex);
    }
    gate_mutex.unlock ();
}

void let_through (int writes) {
    gate_mutex.lock ();
    gate_released = writes;
    gate_cond.broadcast ();
    gate_mutex.unlock ();
    pause_for (300);
}

void hold_writes () {
    gate_calls = 0;
    gate_released = 0;
    Notifications.Notification.write_hook = gate;
}

HashTable<string, Variant> small_picture () {
    var pixels = new uint8[64 * 64 * 3];
    var hints = new HashTable<string, Variant> (str_hash, str_equal);
    hints["image-data"] = new Variant.tuple ({
        new Variant.int32 (64), new Variant.int32 (64), new Variant.int32 (64 * 3), new Variant.boolean (false),
        new Variant.int32 (8), new Variant.int32 (3),
        new Variant.from_bytes (new VariantType ("ay"), new Bytes (pixels), true)
    });
    return hints;
}

// One that arrives after everything was cleared, while the cleared one is still being written, keeps its picture
void test_picture_after_clear (void* fixture) {
    hold_writes ();
    post_notification ("mail", "Cleared", "", {}, small_picture ());
    until (() => gate_calls == 1, "the first write");
    popover.activate_action (Wingpanel.Indicator.MESSAGES + ".clear-all", null);
    post_notification ("mail", "Later", "", {}, small_picture ());
    pause_for (300);
    let_through (1);
    let_through (2);
    let_through (3);
    Notifications.Notification.write_hook = null;
    until (() => items ().length == 1, "the later one");
    var path = item_titled ("Later").notification.image_path;
    assert_cmpstr (path, CompareOperator.NE, "");
    assert_true (FileUtils.test (path, FileTest.EXISTS));
}

// What is cleared while waiting for its picture is let go of
void test_cleared_arrivals_freed (void* fixture) {
    foreach (unowned var action in new string[] { "clear-app", "clear-all" }) {
        hold_writes ();
        gate_freed = 0;
        post_notification ("mail", "Written", "", {}, small_picture ());
        until (() => gate_calls == 1, "the write");
        if (action == "clear-app") {
            popover.activate_action (Wingpanel.Indicator.MESSAGES + ".clear-app", "s", "mail.desktop");
        } else {
            popover.activate_action (Wingpanel.Indicator.MESSAGES + ".clear-all", null);
        }
        let_through (1);
        Notifications.Notification.write_hook = null;
        until (() => AtomicInt.get (ref gate_freed) == 1, "it to be freed");
    }
}

/* A photograph sent along is stored no larger than it can be of use */
void test_large_image (void* fixture) {
    var pixels = new uint8[800 * 400 * 3];
    var hints = new HashTable<string, Variant> (str_hash, str_equal);
    hints["image-data"] = new Variant.tuple ({
        new Variant.int32 (800), new Variant.int32 (400), new Variant.int32 (800 * 3), new Variant.boolean (false),
        new Variant.int32 (8), new Variant.int32 (3),
        new Variant.from_bytes (new VariantType ("ay"), new Bytes (pixels), true)
    });
    post_notification ("mail", "Holiday", "", {}, hints);
    until (() => item_titled ("Holiday") != null, "it");

    int width, height;
    assert_nonnull (Gdk.Pixbuf.get_file_info (item_titled ("Holiday").notification.image_path, out width, out height));
    assert_cmpint (width, CompareOperator.EQ, 512);
    assert_cmpint (height, CompareOperator.EQ, 256);
}

/* A row used again keeps nothing of the notification it showed before */
void test_row_reused (void* fixture) {
    var first = new Notifications.Notification ("a", "Mail", "mail-unread", "First", "body", "", { "reply", "Reply" },
                                  "mail.desktop", 1, 0, ":1.1", false);
    var second = new Notifications.Notification ("b", "Mail", "mail-unread", "Second", "body", "", {},
                                   "mail.desktop", 1, 0, ":1.1", false);
    var headers = new HashTable<string, bool> (str_hash, str_equal);
    headers["mail.desktop"] = true; // its group is open
    new Settings ("org.orbylis.panel.notifications").set_value ("headers", headers);
    var item = new ListItem ();
    var removed = 0;
    item.remove.connect (() => removed++);
    var frame = new Gtk.Window () { child = item, application = app };
    item.bind (first);
    frame.present ();
    var revealer = (Gtk.Revealer) item.get_first_child ();
    until (() => revealer.child_revealed, "it to open");
    assert_nonnull (button_labelled (item, "Reply"));
    // Being dismissed, the row is taken for another one before it has slid away
    button_with_icon (item, "window-close-symbolic").clicked ();
    item.unbind ();
    item.bind (second);
    assert_null (button_labelled (item, "Reply"));

    // Sliding shut, as when its app's group is collapsed, dismisses nothing now
    until (() => revealer.child_revealed, "it to open again");
    revealer.reveal_child = false;
    until (() => !revealer.child_revealed, "it to close");
    assert_cmpint (removed, CompareOperator.EQ, 0);
    item.unbind ();
    frame.destroy ();
}

// The history is on disk, where the next case's panel would find it
void forget_history () {
    var path = Store.default_path ();
    foreach (unowned var suffix in new string[] { "", "-wal", "-shm" }) {
        FileUtils.unlink (path + suffix);
    }
}

// A panel that starts with a saved list shows it: in a process of its own, as a panel is made once
void test_restored () {
    if (!Test.subprocess ()) {
        Test.trap_subprocess (null, 60 * TimeSpan.SECOND, TestSubprocessFlags.DEFAULT);
        Test.trap_assert_passed ();
        return;
    }
    try {
        FileUtils.set_contents (Path.build_filename (Environment.get_user_cache_dir (), ".notifications.session"),
            "[1.2]\nUnixTime=1\nAppIcon=mail-unread\nAppName=Mail\nBody=b\nImage=\nDesktopID=mail.desktop\nSender=:1.1\n"
            + "Summary=From before\nActions=default;;\nReplacesID=0\nHasTempFile=false\n");
    } catch (FileError e) {
        assert_no_error (e);
    }
    build_panel ();
    until (() => item_titled ("From before") != null, "the saved one");
    assert_cmpuint (item_titled ("From before").notification.server_id, CompareOperator.EQ, 0);
    forget_history ();
}

void save_long_list (int length, string[] apps) {
    var file = new StringBuilder ();
    for (var i = 0; i < length; i++) {
        file.append_printf ("[%d.0]\nUnixTime=%d\nAppIcon=mail-unread\nAppName=Mail\nBody=b\nImage=\nDesktopID=%s.desktop\n"
                            + "Sender=:1.1\nSummary=n%d\nActions=default;;\nReplacesID=0\nHasTempFile=false\n",
                            i, i + 1, apps[i % apps.length], i);
    }
    try {
        FileUtils.set_contents (Path.build_filename (Environment.get_user_cache_dir (), ".notifications.session"), file.str);
    } catch (FileError e) {
        assert_no_error (e);
    }
}

// What is cleared while the list is still being read does not turn up with a later page
void test_cleared_while_loading () {
    if (!Test.subprocess ()) {
        Test.trap_subprocess (null, 60 * TimeSpan.SECOND, TestSubprocessFlags.DEFAULT);
        Test.trap_assert_passed ();
        return;
    }
    save_long_list (1000, { "mail", "chat", "a", "b", "c", "d", "e", "f", "g", "h" });
    indicator = get_indicator (Module.open (null, ModuleFlags.LAZY), Wingpanel.ServerType.SESSION);
    icon = indicator.get_display_widget ();
    popover = indicator.get_widget ();
    popover.activate_action (Wingpanel.Indicator.MESSAGES + ".clear-app", "s", "mail.desktop");
    var list = (Gtk.ListView) find_all (popover, typeof (Gtk.ListView))[0];
    until (() => "900 notifications" in icon.tooltip_markup, "the other applications'");
    pause_for (800); // past the time the header takes to go
    assert_cmpuint (list.model.get_n_items (), CompareOperator.EQ, 900);
    assert_false ("n990;" in saved_titles ());
    forget_history ();
}

// A long saved list is added a page at a time, newest first
void test_restored_many () {
    if (!Test.subprocess ()) {
        Test.trap_subprocess (null, 60 * TimeSpan.SECOND, TestSubprocessFlags.DEFAULT);
        Test.trap_assert_passed ();
        return;
    }
    // Twenty applications, none with so many that any are dropped
    string[] apps = {};
    for (var i = 0; i < 20; i++) {
        apps += "app%d".printf (i);
    }
    save_long_list (1000, apps);
    indicator = get_indicator (Module.open (null, ModuleFlags.LAZY), Wingpanel.ServerType.SESSION);
    icon = indicator.get_display_widget ();
    popover = indicator.get_widget ();
    var list = (Gtk.ListView) find_all (popover, typeof (Gtk.ListView))[0];
    var changes = 0;
    list.model.items_changed.connect (() => changes++);
    until (() => list.model.get_n_items () == 1000, "all of them");
    assert_cmpint (changes, CompareOperator.LE, 1000 / 100);
    assert_cmpstr (((Notifications.Notification) list.model.get_item (0)).summary, CompareOperator.EQ, "n999");
    until (() => "1000 notifications from 20 apps" in icon.tooltip_markup, "the tooltip");
    forget_history ();
}

/* ---- Set up once ---- */

void desktop_file (string name, string title) {
    var folder = Path.build_filename (root, "data", "applications");
    DirUtils.create_with_parents (folder, 0700);
    try {
        FileUtils.set_contents (Path.build_filename (folder, name + ".desktop"),
            "[Desktop Entry]\nType=Application\nName=%s\nIcon=mail-unread\nExec=touch %s/launched\n".printf (title, root));
    } catch (FileError e) {
        assert_no_error (e);
    }
}

DBusConnection connect_to_bus () throws Error {
    var connection = new DBusConnection.for_address_sync (test_bus.get_bus_address (),
        DBusConnectionFlags.AUTHENTICATION_CLIENT | DBusConnectionFlags.MESSAGE_BUS_CONNECTION);
    connection.exit_on_close = false;
    return connection;
}

// Asked with blocking calls, so it answers from a thread of its own
void serve_accounts () {
    var context = new MainContext ();
    var ready = 0;
    new Thread<void> ("accounts", () => {
        context.push_thread_default ();
        try {
            var connection = connect_to_bus ();
            connection.register_object ("/org/freedesktop/Accounts", new FakeAccounts ());
            connection.call_sync ("org.freedesktop.DBus", "/org/freedesktop/DBus", "org.freedesktop.DBus", "RequestName",
                new Variant ("(su)", "org.freedesktop.Accounts", 0), null, DBusCallFlags.NONE, -1);
            AtomicInt.set (ref ready, 1);
            new MainLoop (context).run ();
        } catch (Error e) {
            assert_no_error (e);
        }
    });
    while (AtomicInt.get (ref ready) == 0) {
        Thread.usleep (1000);
    }
}

void add (TestSuite suite, string name, TestFixtureFunc body) {
    suite.add (new TestCase (name, set_up, body, tear_down));
}

int main (string[] args) {
    // Everything of the test's own, under the folder run-digest.sh made
    root = Environment.get_variable ("FAKE_STATE");
    Environment.set_variable ("HOME", root, true);
    Environment.set_variable ("XDG_DATA_HOME", Path.build_filename (root, "data"), true);
    Environment.set_variable ("XDG_CONFIG_HOME", Path.build_filename (root, "config"), true);
    Environment.set_variable ("GIO_USE_VFS", "local", true);
    Environment.set_variable ("GDK_DEBUG", "no-portals", true);
    // Whether AI is on is asked of the stand-in model service, not of this account's setting or a parent's rule
    Environment.set_variable ("ORBYLIS_MODELS_SOCKET",
                              Path.build_filename (root, "orbylis-models", "api.sock"), true);
    desktop_file ("mail", "Mail");
    desktop_file ("chat", "Chat");
    desktop_file ("gala-other", "Other");

    Test.init (ref args);
    // GTK and Granite warn about the display and the desktop they find, which is not the panel's doing
    Log.set_always_fatal (LogLevelFlags.LEVEL_ERROR | LogLevelFlags.LEVEL_CRITICAL);

    // Starting a test bus forgets the display
    var x11 = Environment.get_variable ("DISPLAY");
    var wayland = Environment.get_variable ("WAYLAND_DISPLAY");
    test_bus = new TestDBus (TestDBusFlags.NONE);
    test_bus.up ();
    if (x11 != null) {
        Environment.set_variable ("DISPLAY", x11, true);
    }
    if (wayland != null) {
        Environment.set_variable ("WAYLAND_DISPLAY", wayland, true);
    }
    Environment.set_variable ("DBUS_SYSTEM_BUS_ADDRESS", test_bus.get_bus_address (), true);

    if (!Gtk.init_check ()) {
        test_bus.stop ();
        return 77;
    }

    try {
        server_connection = connect_to_bus ();
        client = connect_to_bus ();
        server = new FakeServer ();
        server_connection.register_object ("/org/freedesktop/Notifications", server);
        server_connection.register_object ("/org/freedesktop/UPower", new FakePower ());
        server_actions = new SimpleActionGroup ();
        // The server's actions: "close", and each notification's own, named by its id
        var close = new SimpleAction ("close", new VariantType ("au"));
        close.activate.connect ((parameter) => activated += "close %s".printf (parameter.print (true).replace ("@au ", "")));
        server_actions.add_action (close);
        for (var id = 1; id <= 60; id++) {
            foreach (unowned var name in new string[] { "default", "reply" }) {
                var action = new SimpleAction ("%d.%s".printf (id, name), null);
                action.activate.connect (() => activated += action.name);
                server_actions.add_action (action);
            }
        }
        server_connection.export_action_group ("/org/freedesktop/Notifications", server_actions);
        foreach (unowned var name in new string[] { "org.freedesktop.Notifications", "org.freedesktop.UPower" }) {
            server_connection.call_sync ("org.freedesktop.DBus", "/org/freedesktop/DBus", "org.freedesktop.DBus",
                "RequestName", new Variant ("(su)", name, 0), null, DBusCallFlags.NONE, -1);
        }

        app = new Gtk.Application ("org.orbylis.NotificationsPanelTest", ApplicationFlags.NON_UNIQUE);
        app.register ();
        Application.set_default (app);
        Bus.get_sync (BusType.SESSION).exit_on_close = false;
    } catch (Error e) {
        assert_no_error (e);
    }
    serve_accounts ();
    Granite.init ();

    var suite = new TestSuite ("panel");
    add (suite, "empty", test_empty);
    add (suite, "received", test_received);
    add (suite, "not-kept", test_not_kept);
    add (suite, "closed-by-the-server", test_closed_by_the_server);
    add (suite, "dismissed", test_dismissed);
    add (suite, "opened", test_opened);
    add (suite, "clearing", test_clearing);
    add (suite, "collapsing", test_collapsing);
    add (suite, "do-not-disturb", test_do_not_disturb);
    add (suite, "summary", test_summary);
    add (suite, "capped", test_capped);
    add (suite, "clear-app-batched", test_clear_app_batched);
    add (suite, "row-freed", test_row_freed);
    add (suite, "header-freed", test_header_freed);
    add (suite, "row-image", test_row_image);
    add (suite, "image-not-encoded-at-once", test_image_not_encoded_at_once);
    add (suite, "summary-closed", test_summary_closed);
    add (suite, "large-image", test_large_image);
    add (suite, "row-reused", test_row_reused);
    add (suite, "picture-keeps-order", test_picture_keeps_order);
    add (suite, "picture-after-clear", test_picture_after_clear);
    add (suite, "cleared-arrivals-freed", test_cleared_arrivals_freed);
    TestSuite.get_root ().add_suite ((owned) suite);
    Test.add_func ("/panel-restored", test_restored);
    Test.add_func ("/panel-restored-many", test_restored_many);
    Test.add_func ("/panel-cleared-while-loading", test_cleared_while_loading);
    var status = Test.run ();
    if (window != null) {
        window.destroy ();
    }
    test_bus.stop ();
    return status;
}
