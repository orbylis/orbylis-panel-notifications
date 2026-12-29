// The notification history and the writing of notification images. Needs no display and no bus.
using Notifications;

[CCode (cname = "g_assert_cmpint", cheader_filename = "glib.h")]
extern void assert_cmpint64 (int64 n1, CompareOperator cmp, int64 n2);

string root;
string database;

// Runs the loop until the call that was given `done` has returned
class Wait {
    private MainLoop loop = new MainLoop ();
    public AsyncResult result;

    public void done (Object? source, AsyncResult res) {
        result = res;
        loop.quit ();
    }

    public AsyncResult finish () {
        loop.run ();
        return result;
    }
}

void add (Store store, Notifications.Notification n) {
    var wait = new Wait ();
    store.add.begin (n, wait.done);
    try {
        store.add.end (wait.finish ());
    } catch (Error e) {
        assert_no_error (e);
    }
}

void dismiss (Store store, Notifications.Notification n) {
    var wait = new Wait ();
    store.remove.begin ({ n }, wait.done);
    try {
        store.remove.end (wait.finish ());
    } catch (Error e) {
        assert_no_error (e);
    }
}

void remove_app (Store store, string app) {
    var wait = new Wait ();
    store.remove_app.begin (app, wait.done);
    try {
        store.remove_app.end (wait.finish ());
    } catch (Error e) {
        assert_no_error (e);
    }
}

void clear (Store store) {
    var wait = new Wait ();
    store.clear.begin (wait.done);
    try {
        store.clear.end (wait.finish ());
    } catch (Error e) {
        assert_no_error (e);
    }
}

Notifications.Notification[] page (Store store, Store.Cursor cursor, uint limit) {
    var wait = new Wait ();
    store.load.begin (cursor, limit, wait.done);
    try {
        return store.load.end (wait.finish ());
    } catch (Error e) {
        assert_no_error (e);
    }
    return {};
}

// What the next login would be shown
Notifications.Notification[] saved () {
    var store = new Store (database);
    return page (store, new Store.Cursor (), 10000);
}

Notifications.Notification sent (string title, string app = "chat.desktop", int64 time = 1000, string image = "", bool temporary = false) {
    var n = new Notifications.Notification ("", "Chat", "mail-unread", title, "b", image, { "default", "", "reply", "Reply; \"now\"" },
                              app, time, 3, ":1.1", temporary);
    n.server_id = 7;
    return n;
}

void set_up (void* fixture) {
    try {
        root = DirUtils.make_tmp ("store-XXXXXX");
    } catch (Error e) {
        assert_no_error (e);
    }
    database = Path.build_filename (root, "share", "org.orbylis.panel", "notifications.db");
    DirUtils.create_with_parents (Environment.get_user_cache_dir (), 0700);
    FileUtils.unlink (legacy ());
}

void remove_tree (string path) {
    try {
        var dir = Dir.open (path);
        unowned string? name;
        while ((name = dir.read_name ()) != null) {
            remove_tree (Path.build_filename (path, name));
        }
    } catch (FileError e) {
        // A plain file
    }
    FileUtils.remove (path);
}

void tear_down (void* fixture) {
    remove_tree (root);
}

string legacy () {
    return Path.build_filename (Environment.get_user_cache_dir (), ".notifications.session");
}

// The database seen through a connection of the test's own
string[] query (string sql) {
    string[] found = {};
    var adapter = new Gom.Adapter ();
    var done = false;
    try {
        adapter.open_sync (database);
    } catch (Error e) {
        assert_no_error (e);
    }
    var mutex = Mutex ();
    var cond = Cond ();
    adapter.queue_read (() => {
        var command = (Gom.Command) Object.new (typeof (Gom.Command), "adapter", adapter, "sql", sql);
        Gom.Cursor cursor;
        try {
            command.execute (out cursor);
            while (cursor.next ()) {
                found += cursor.get_column_string (0);
            }
        } catch (Error e) {
            assert_no_error (e);
        }
        mutex.lock ();
        done = true;
        cond.signal ();
        mutex.unlock ();
    });
    mutex.lock ();
    while (!done) {
        cond.wait (mutex);
    }
    mutex.unlock ();
    try {
        adapter.close_sync ();
    } catch (Error e) {
        assert_no_error (e);
    }
    return found;
}

void test_schema (void* fixture) {
    var store = new Store (database);
    add (store, sent ("Dana"));

    foreach (unowned var suffix in new string[] { "", "-wal", "-shm" }) {
        Posix.Stat info;
        assert_cmpint (Posix.stat (database + suffix, out info), CompareOperator.EQ, 0);
        assert_cmpint ((int) (info.st_mode & 0777), CompareOperator.EQ, 0600);
    }
    assert_cmpstr (query ("PRAGMA user_version")[0], CompareOperator.EQ, "1");
    assert_cmpstr (query ("PRAGMA journal_mode")[0], CompareOperator.EQ, "wal");
    assert_cmpstr (string.joinv (" ", query ("SELECT name FROM pragma_table_info('notifications')")), CompareOperator.EQ,
                   "id time notification-id replaces-id sender desktop-id app-name app-icon summary body image-path "
                   + "has-temp-file actions urgency category resident suppress-sound sound expire-timeout badge-icon");
    assert_cmpstr (query ("SELECT dflt_value FROM pragma_table_info('notifications') WHERE name = 'urgency'")[0], CompareOperator.EQ, "1");
    assert_cmpstr (query ("SELECT dflt_value FROM pragma_table_info('notifications') WHERE name = 'expire-timeout'")[0], CompareOperator.EQ, "-1");
    assert_cmpstr (string.joinv (" ", query ("SELECT name FROM sqlite_master WHERE type = 'index' ORDER BY name")),
                   CompareOperator.EQ, "notifications_app notifications_newest");
    assert_cmpstr (query ("SELECT actions FROM notifications")[0], CompareOperator.EQ, "[\"default\",\"\",\"reply\",\"Reply; \\\"now\\\"\"]");
}

void test_saved (void* fixture) {
    var n = sent ("Invoice due", "mail.desktop", 5000000000);
    n.notification_id = uint32.MAX;
    n.urgency = 2;
    n.category = "email.arrived";
    n.resident = true;
    n.suppress_sound = true;
    n.sound = "bell";
    n.expire_timeout = 5000;
    n.badge_icon = new ThemedIcon ("dialog-warning");
    add (new Store (database), n);
    assert_cmpint64 (n.row_id, CompareOperator.GT, 0);

    var found = saved ();
    assert_cmpuint (found.length, CompareOperator.EQ, 1);
    var got = found[0];
    assert_cmpint64 (got.row_id, CompareOperator.EQ, n.row_id);
    assert_cmpint64 (got.timestamp.to_unix (), CompareOperator.EQ, 5000000000);
    assert_cmpuint (got.notification_id, CompareOperator.EQ, uint32.MAX);
    assert_cmpuint (got.replaces_id, CompareOperator.EQ, 3);
    assert_cmpuint (got.server_id, CompareOperator.EQ, 0);
    assert_cmpstr (got.sender, CompareOperator.EQ, ":1.1");
    assert_cmpstr (got.desktop_id, CompareOperator.EQ, "mail.desktop");
    assert_cmpstr (got.app_name, CompareOperator.EQ, "Chat");
    assert_cmpstr (got.app_icon, CompareOperator.EQ, "mail-unread");
    assert_cmpstr (got.summary, CompareOperator.EQ, "Invoice due");
    assert_cmpstr (got.message_body, CompareOperator.EQ, "b");
    assert_cmpstr (string.joinv ("|", got.actions), CompareOperator.EQ, "default||reply|Reply; \"now\"");
    assert_cmpint (got.urgency, CompareOperator.EQ, 2);
    assert_cmpstr (got.category, CompareOperator.EQ, "email.arrived");
    assert_true (got.resident);
    assert_true (got.suppress_sound);
    assert_cmpstr (got.sound, CompareOperator.EQ, "bell");
    assert_cmpint (got.expire_timeout, CompareOperator.EQ, 5000);
    assert_cmpstr (got.badge_icon.to_string (), CompareOperator.EQ, "dialog-warning");
}

// Newest first, in pages that neither overlap nor take in what arrives meanwhile
void test_pages (void* fixture) {
    var store = new Store (database);
    int[] times = { 10, 30, 20, 20, 20, 5 };
    for (int i = 0; i < times.length; i++) {
        add (store, sent ("%d".printf (i), "chat.desktop", times[i]));
    }
    var cursor = new Store.Cursor ();
    var seen = new StringBuilder ();
    foreach (unowned var n in page (store, cursor, 2)) {
        seen.append (n.summary);
    }
    add (store, sent ("new", "chat.desktop", 20));
    Notifications.Notification[] next;
    while ((next = page (store, cursor, 2)).length > 0) {
        foreach (unowned var n in next) {
            seen.append (n.summary);
        }
    }
    assert_cmpstr (seen.str, CompareOperator.EQ, "143205");
}

// One dismissed after a restore does not come back
void test_removed_restored (void* fixture) {
    add (new Store (database), sent ("Dana"));
    var next = new Store (database);
    var restored = page (next, new Store.Cursor (), 10);
    assert_cmpuint (restored.length, CompareOperator.EQ, 1);
    dismiss (next, restored[0]);
    assert_cmpuint (saved ().length, CompareOperator.EQ, 0);
}

// Nor one the server let go of first; a replacement in the same second stays
void test_removed_replaced (void* fixture) {
    var store = new Store (database);
    var old = sent ("10%");
    add (store, old);
    old.server_id = 0;
    add (store, sent ("100%"));
    dismiss (store, old);
    dismiss (store, old); // the list can ask twice
    var left = saved ();
    assert_cmpuint (left.length, CompareOperator.EQ, 1);
    assert_cmpstr (left[0].summary, CompareOperator.EQ, "100%");
}

// Asked for while the one to remove is still on its way to the file
void test_removed_at_once (void* fixture) {
    var store = new Store (database);
    var n = sent ("Gone");
    store.add.begin (n);
    dismiss (store, n);
    assert_cmpuint (saved ().length, CompareOperator.EQ, 0);
}

string file_with (string title) {
    var path = Path.build_filename (root, title);
    try {
        FileUtils.set_contents (path, "picture");
    } catch (FileError e) {
        assert_no_error (e);
    }
    return path;
}

// An application's are removed together, with their temporary pictures; another's and other files stay
void test_remove_app (void* fixture) {
    var store = new Store (database);
    var mine = file_with ("senders");
    var temporary = file_with ("temporary");
    var other = file_with ("other");
    add (store, sent ("SECRET-ONE", "mail.desktop", 1, temporary, true));
    add (store, sent ("SECRET-TWO", "mail.desktop", 2, mine, false));
    add (store, sent ("Kept", "chat.desktop", 3, other, true));
    remove_app (store, "mail.desktop");
    assert_false (FileUtils.test (temporary, FileTest.EXISTS));
    assert_true (FileUtils.test (mine, FileTest.EXISTS));
    assert_true (FileUtils.test (other, FileTest.EXISTS));
    assert_false (kept_on_disk ("SECRET"));
    var left = saved ();
    assert_cmpuint (left.length, CompareOperator.EQ, 1);
    assert_cmpstr (left[0].summary, CompareOperator.EQ, "Kept");
}

bool file_holds (string file, string text) {
    uint8[] data;
    try {
        FileUtils.get_data (file, out data);
    } catch (FileError e) {
        return false;
    }
    for (int i = 0; i + text.length <= data.length; i++) {
        if (Memory.cmp (&data[i], text, text.length) == 0) {
            return true;
        }
    }
    return false;
}

bool kept_on_disk (string text) {
    return file_holds (database, text) || file_holds (database + "-wal", text);
}

// Cleared ones are not written back with the next one, and leave nothing behind
void test_cleared (void* fixture) {
    var store = new Store (database);
    var temporary = file_with ("temporary");
    add (store, sent ("SECRET", "mail.desktop", 1, temporary, true));
    store.add.begin (sent ("SECRET-TOO"));
    clear (store);
    assert_false (FileUtils.test (temporary, FileTest.EXISTS));
    assert_false (kept_on_disk ("SECRET"));
    add (store, sent ("After"));
    var left = saved ();
    assert_cmpuint (left.length, CompareOperator.EQ, 1);
    assert_cmpstr (left[0].summary, CompareOperator.EQ, "After");
}

void test_temporary_picture_removed (void* fixture) {
    var store = new Store (database);
    var temporary = file_with ("temporary");
    var n = sent ("Photo", "mail.desktop", 1, temporary, true);
    add (store, n);
    dismiss (store, n);
    assert_false (FileUtils.test (temporary, FileTest.EXISTS));
}

// An application keeps its newest hundred; the rest go, with their pictures
void test_capped (void* fixture) {
    var store = new Store (database);
    var temporary = file_with ("temporary");
    add (store, sent ("Message 0;", "mail.desktop", 1000, temporary, true));
    for (var i = 1; i < 103; i++) {
        add (store, sent ("Message %d;".printf (i), "mail.desktop"));
    }
    add (store, sent ("Another app's", "chat.desktop", 1));
    var left = saved ();
    assert_cmpuint (left.length, CompareOperator.EQ, 101);
    assert_cmpstr (left[99].summary, CompareOperator.EQ, "Message 3;");
    assert_cmpstr (left[100].summary, CompareOperator.EQ, "Another app's");
    assert_false (FileUtils.test (temporary, FileTest.EXISTS));
    assert_false (kept_on_disk ("Message 0;"));
}

void test_imported_capped (void* fixture) {
    var temporary = file_with ("temporary");
    var list = new StringBuilder ();
    for (var i = 0; i < 103; i++) {
        list.append_printf ("[%d.0]\nUnixTime=%d\nAppIcon=\nAppName=Old\nBody=b\nImage=%s\nDesktopID=a.desktop\n"
                            + "Sender=:1.1\nSummary=n%d\nActions=x;\nReplacesID=0\nHasTempFile=%s\n",
                            i, i + 1, i == 0 ? temporary : "", i, (i == 0).to_string ());
    }
    write_old_list (list.str);
    var store = new Store (database);
    // What opening the database did, before any page is asked for
    add (store, sent ("Another"));
    assert_false (FileUtils.test (temporary, FileTest.EXISTS));
    assert_cmpstr (query ("SELECT COUNT(*) || '' FROM notifications WHERE \"desktop-id\" = 'a.desktop'")[0],
                   CompareOperator.EQ, "100");
}

// However it came to hold more, what is shown at login is no more than the hundred
void test_loaded_capped (void* fixture) {
    add (new Store (database), sent ("Newest", "mail.desktop", 1000000));
    query ("WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < 150) "
           + "INSERT INTO notifications (\"time\", \"desktop-id\", \"app-name\", \"app-icon\", sender, summary, body, "
           + "\"image-path\", actions, category, sound, \"badge-icon\", \"has-temp-file\", resident, \"suppress-sound\") "
           + "SELECT 1000 + i, 'mail.desktop', 'App', '', '', 't' || i, 'b', '', '[]', '', '', '', 0, 0, 0 FROM n");
    var left = saved ();
    assert_cmpuint (left.length, CompareOperator.EQ, 100);
    assert_cmpstr (left[0].summary, CompareOperator.EQ, "Newest");
    assert_cmpstr (left[99].summary, CompareOperator.EQ, "t52");
}

// The old list is deleted once imported, so by then the database file itself has to hold it, synced: the log
// beside it is not synced at each commit
void test_imported_durably (void* fixture) {
    write_old_list ("[1.2]\nUnixTime=1\nAppIcon=\nAppName=Old\nBody=b\nImage=\nDesktopID=a.desktop\nSender=:1.1\n"
                    + "Summary=CARRIED-OVER\nActions=x;\nReplacesID=0\nHasTempFile=false\n");
    var store = new Store (database);
    assert_cmpuint (page (store, new Store.Cursor (), 10).length, CompareOperator.EQ, 1);
    assert_false (FileUtils.test (legacy (), FileTest.EXISTS));
    assert_true (file_holds (database, "CARRIED-OVER"));
}

// One that could not be imported is still cleared, or it would be imported another time
void test_cleared_old_list (void* fixture) {
    write_old_list ("SECRET, and no list");
    GLib.Test.expect_message ("org.orbylis.panel.notifications", LogLevelFlags.LEVEL_WARNING, "*cannot be imported*");
    var store = new Store (database);
    clear (store);
    GLib.Test.assert_expected_messages ();
    assert_false (FileUtils.test (legacy (), FileTest.EXISTS));
}

void test_cleared_without_database (void* fixture) {
    write_old_list ("SECRET");
    var plain = file_with ("a file where the folder would be");
    GLib.Test.expect_message ("org.orbylis.panel.notifications", LogLevelFlags.LEVEL_WARNING, "*No notification history*");
    var store = new Store (Path.build_filename (plain, "folder", "notifications.db"));
    var wait = new Wait ();
    store.clear.begin (wait.done);
    try {
        store.clear.end (wait.finish ());
        assert_not_reached ();
    } catch (Error e) {
        // There is no history to clear, and the caller is told
    }
    GLib.Test.assert_expected_messages ();
    assert_false (FileUtils.test (legacy (), FileTest.EXISTS));
}

// The copy set aside from a damaged database holds old notifications too
void test_cleared_damaged_copy (void* fixture) {
    var store = new Store (database);
    add (store, sent ("Kept"));
    try {
        FileUtils.set_contents (database + ".broken", "SECRET");
    } catch (FileError e) {
        assert_no_error (e);
    }
    clear (store);
    assert_false (FileUtils.test (database + ".broken", FileTest.EXISTS));
}

// Dismissed text does not stay readable in the log
void test_removed_from_disk (void* fixture) {
    var store = new Store (database);
    var n = sent ("SECRET");
    add (store, n);
    dismiss (store, n);
    assert_false (kept_on_disk ("SECRET"));
}

void write_old_list (string content) {
    try {
        FileUtils.set_contents (legacy (), content);
    } catch (FileError e) {
        assert_no_error (e);
    }
}

// The list earlier versions kept, including one from before the later keys, is read once
void test_imported (void* fixture) {
    try {
        FileUtils.set_contents (legacy (),
            "[1.2]\nUnixTime=1\nAppIcon=\nAppName=Old\nBody=b\nImage=\nDesktopID=a.desktop\nSender=:1.1\nSummary=first\n"
            + "Actions=x;\nReplacesID=0\nHasTempFile=false\n"
            + "[2.3]\nUnixTime=2\nAppIcon=\nAppName=Old\nBody=b\nImage=\nDesktopID=a.desktop\nSender=:1.1\nSummary=second\n"
            + "Actions=default;;\nReplacesID=0\nHasTempFile=false\nID=3\nUrgency=2\nCategory=c\nResident=true\n"
            + "SuppressSound=true\nSound=s\nExpireTimeout=10\nBadge=dialog-warning\n"
            + "[broken]\nUnixTime=nothing\n");
    } catch (FileError e) {
        assert_no_error (e);
    }
    GLib.Test.expect_message ("org.orbylis.panel.notifications", LogLevelFlags.LEVEL_WARNING, "*cannot be read*");
    var found = saved ();
    GLib.Test.assert_expected_messages ();
    assert_cmpuint (found.length, CompareOperator.EQ, 2);
    assert_cmpstr (found[0].summary, CompareOperator.EQ, "second");
    assert_cmpint (found[0].urgency, CompareOperator.EQ, 2);
    assert_cmpuint (found[0].notification_id, CompareOperator.EQ, 3);
    assert_cmpstr (found[0].category, CompareOperator.EQ, "c");
    assert_true (found[0].resident && found[0].suppress_sound);
    assert_cmpint (found[0].expire_timeout, CompareOperator.EQ, 10);
    assert_cmpint (found[1].urgency, CompareOperator.EQ, 1);
    assert_cmpint (found[1].expire_timeout, CompareOperator.EQ, -1);
    assert_false (FileUtils.test (legacy (), FileTest.EXISTS));
    assert_cmpuint (saved ().length, CompareOperator.EQ, 2);
}

void test_damaged (void* fixture) {
    DirUtils.create_with_parents (Path.get_dirname (database), 0700);
    try {
        FileUtils.set_contents (database, string.nfill (8192, 'x'));
    } catch (FileError e) {
        assert_no_error (e);
    }
    GLib.Test.expect_message ("org.orbylis.panel.notifications", LogLevelFlags.LEVEL_WARNING, "*Starting a new*");
    add (new Store (database), sent ("Fresh"));
    GLib.Test.assert_expected_messages ();
    assert_cmpuint (saved ().length, CompareOperator.EQ, 1);
}

// A long history is read in pages, newest first, without holding up the loop
void test_long_history (void* fixture) {
    add (new Store (database), sent ("Newest", "chat.desktop", 1000000));
    query ("WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < 49999) "
           + "INSERT INTO notifications (\"time\", \"desktop-id\", \"app-name\", \"app-icon\", sender, summary, body, "
           + "\"image-path\", actions, category, sound, \"badge-icon\", \"has-temp-file\", resident, \"suppress-sound\") "
           + "SELECT 1000 + i / 3, 'app' || (i % 500), 'App', '', '', 'title', 'body', '', '[]', '', '', '', 0, 0, 0 FROM n");

    var store = new Store (database);
    var cursor = new Store.Cursor ();
    var loop = new MainLoop ();
    var total = 0;
    var stall = new Test.Stall ();
    var timer = new Timer ();
    double first = 0;
    read_all.begin (store, cursor, (obj, res) => {
        total = read_all.end (res);
        loop.quit ();
    });
    var first_page = page (store, new Store.Cursor (), 200);
    first = timer.elapsed ();
    loop.run ();
    assert_cmpint ((int) stall.finish (20), CompareOperator.LT, (int) Test.Stall.LIMIT_MS);
    GLib.Test.message ("first page after %.3f s, all after %.3f s", first, timer.elapsed ());
    assert_cmpuint (first_page.length, CompareOperator.EQ, 200);
    assert_cmpstr (first_page[0].summary, CompareOperator.EQ, "Newest");
    assert_cmpint (total, CompareOperator.EQ, 50000);
    assert_true (timer.elapsed () < 15);
}

async int read_all (Store store, Store.Cursor cursor) {
    var total = 0;
    try {
        Notifications.Notification[] next = {};
        do {
            next = yield store.load (cursor, 500);
            total += next.length;
        } while (next.length == 500);
    } catch (Error e) {
        assert_no_error (e);
    }
    return total;
}

// A large picture is shrunk and written away from the main loop
void test_picture_written (void* fixture) {
    const int WIDTH = 6000;
    const int HEIGHT = 3000;
    var pixels = new uint8[WIDTH * HEIGHT * 3];
    var hints = new VariantBuilder (new VariantType ("a{sv}"));
    hints.add ("{sv}", "image-data", new Variant.tuple ({
        new Variant.int32 (WIDTH), new Variant.int32 (HEIGHT), new Variant.int32 (WIDTH * 3), new Variant.boolean (false),
        new Variant.int32 (8), new Variant.int32 (3),
        new Variant.from_bytes (new VariantType ("ay"), new Bytes (pixels), true)
    }));
    var call = new DBusMessage.method_call ("org.freedesktop.Notifications", "/org/freedesktop/Notifications",
                                            "org.freedesktop.Notifications", "Notify");
    call.set_body (new Variant ("(susss^asa{sv}i)", "Mail", 0u, "", "Holiday", "", new string[] {}, hints, -1));
    try {
        call.set_sender (":1.5");
    } catch (Error e) {
        assert_no_error (e);
    }

    var stall = new Test.Stall ();
    var n = new Notifications.Notification.from_message (call, 1);
    assert_true (n.has_pending_image);
    var wait = new Wait ();
    n.write_image.begin (wait.done);
    n.write_image.end (wait.finish ());
    assert_cmpint ((int) stall.finish (20), CompareOperator.LT, (int) Test.Stall.LIMIT_MS);

    assert_false (n.has_pending_image);
    assert_true (n.has_temp_file);
    int width, height;
    assert_nonnull (Gdk.Pixbuf.get_file_info (n.image_path, out width, out height));
    assert_cmpint (width, CompareOperator.EQ, 512);
    assert_cmpint (height, CompareOperator.EQ, 256);
    FileUtils.unlink (n.image_path);
}

void add_case (TestSuite suite, string name, TestFixtureFunc body) {
    suite.add (new TestCase (name, set_up, body, tear_down));
}

int main (string[] args) {
    // Nothing of the person running the test is read or written; set before the directories are first asked for
    try {
        var home = DirUtils.make_tmp ("store-home-XXXXXX");
        Environment.set_variable ("HOME", home, true);
        Environment.set_variable ("XDG_CACHE_HOME", Path.build_filename (home, "cache"), true);
        Environment.set_variable ("XDG_DATA_HOME", Path.build_filename (home, "data"), true);
    } catch (Error e) {
        error (e.message);
    }
    GLib.Test.init (ref args);
    Log.set_always_fatal (LogLevelFlags.LEVEL_ERROR | LogLevelFlags.LEVEL_CRITICAL | LogLevelFlags.LEVEL_WARNING);

    var suite = new TestSuite ("store");
    add_case (suite, "schema", test_schema);
    add_case (suite, "saved", test_saved);
    add_case (suite, "pages", test_pages);
    add_case (suite, "removed-restored", test_removed_restored);
    add_case (suite, "removed-replaced", test_removed_replaced);
    add_case (suite, "removed-at-once", test_removed_at_once);
    add_case (suite, "remove-app", test_remove_app);
    add_case (suite, "cleared", test_cleared);
    add_case (suite, "temporary-picture", test_temporary_picture_removed);
    add_case (suite, "imported", test_imported);
    add_case (suite, "damaged", test_damaged);
    add_case (suite, "capped", test_capped);
    add_case (suite, "imported-capped", test_imported_capped);
    add_case (suite, "loaded-capped", test_loaded_capped);
    add_case (suite, "imported-durably", test_imported_durably);
    add_case (suite, "cleared-old-list", test_cleared_old_list);
    add_case (suite, "cleared-without-database", test_cleared_without_database);
    add_case (suite, "cleared-damaged-copy", test_cleared_damaged_copy);
    add_case (suite, "removed-from-disk", test_removed_from_disk);
    add_case (suite, "long-history", test_long_history);
    add_case (suite, "picture-written", test_picture_written);
    TestSuite.get_root ().add_suite ((owned) suite);
    var status = GLib.Test.run ();
    remove_tree (Environment.get_variable ("HOME"));
    return status;
}
