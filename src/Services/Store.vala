/*
 * SPDX-License-Identifier: LGPL-2.1-or-later
 * SPDX-FileCopyrightText: 2026 Orbylis Desktop
 */

// The notification history, in SQLite through Gom. Everything that touches the database or a file runs on Gom's own
// thread, one job after another in the order the calls were made.
public class Notifications.Store : Object {
    // Where the next page of load () starts; a new one starts at the newest
    public class Cursor {
        internal int64 time = int64.MAX;
        internal int64 id = int64.MAX;
        internal int64 newest_id = -1; // what arrives while pages are being read is not among them
    }

    private delegate void Job () throws Error;

    // An application that sends all day would otherwise grow the history without end
    public const int MAX_PER_APP = 100;

    private const string[] INDEXES = {
        "CREATE INDEX IF NOT EXISTS notifications_newest ON notifications (\"time\" DESC, id DESC)",
        "CREATE INDEX IF NOT EXISTS notifications_app ON notifications (\"desktop-id\")"
    };

    public string path { get; construct; }

    private Gom.Adapter? adapter = null;
    private Gom.Repository repository;
    private Error? broken = null;
    private bool ready = false;
    private Queue<Waiter> waiting = new Queue<Waiter> ();

    private class Waiter {
        public SourceFunc resume;
    }

    public Store (string? path = null) {
        Object (path: path ?? default_path ());
    }

    // Gom's thread waits for work until the database is closed. Nothing is being done: each call holds the store
    ~Store () {
        if (adapter != null) {
            var closing = adapter;
            closing.close_async.begin ((object, result) => {
                try {
                    closing.close_async.end (result);
                } catch (Error e) {
                    warning ("The notification history was not closed: %s", e.message);
                }
            });
        }
    }

    public static string default_path () {
        return Path.build_filename (Environment.get_user_data_dir (), "org.orbylis.panel", "notifications.db");
    }

    construct {
        open.begin ();
    }

    private static string legacy_path () {
        return Path.build_filename (Environment.get_user_cache_dir (), ".notifications.session");
    }

    private async void open () {
        try {
            var folder = File.new_for_path (Path.get_dirname (path));
            try {
                yield folder.make_directory_async ();
            } catch (IOError.EXISTS e) {
            } catch (IOError.NOT_FOUND e) {
                // Only a new account lacks the data directory itself
                DirUtils.create_with_parents (folder.get_path (), 0700);
            }

            yield connect_database ();
            try {
                yield on_thread (set_up);
            } catch (Error e) {
                // A damaged file would leave the panel without a history for ever
                if (!("not a database" in e.message) && !("malformed" in e.message)) {
                    throw e;
                }
                warning ("Starting a new notification history: %s", e.message);
                yield adapter.close_async ();
                FileUtils.rename (path, path + ".broken");
                yield connect_database ();
                yield on_thread (set_up);
            }
        } catch (Error e) {
            warning ("No notification history: %s", e.message);
            broken = e;
        }

        ready = true;
        Waiter? waiter;
        // Each runs as far as queueing its job, so the jobs keep the order of the calls
        while ((waiter = waiting.pop_head ()) != null) {
            waiter.resume ();
        }
    }

    private async void connect_database () throws Error {
        adapter = new Gom.Adapter ();
        yield adapter.open_async (path);
        repository = new Gom.Repository (adapter);
    }

    private async void wait_until_open () throws Error {
        if (!ready) {
            var waiter = new Waiter ();
            waiter.resume = wait_until_open.callback;
            waiting.push_tail (waiter);
            yield;
        }
        if (broken != null) {
            throw broken.copy ();
        }
    }

    private async void on_thread (Job job) throws Error {
        Error? failed = null;
        SourceFunc resume = on_thread.callback;
        var context = MainContext.ref_thread_default ();
        adapter.queue_write (() => {
            try {
                job ();
            } catch (Error e) {
                failed = e;
            }
            var idle = new IdleSource ();
            idle.set_priority (Priority.DEFAULT);
            idle.set_callback (() => resume ());
            idle.attach (context);
        });
        yield;
        if (failed != null) {
            throw failed.copy ();
        }
    }

    /* ---- Everything below a job runs on the database's thread ---- */

    private Gom.Command command (string sql) {
        return (Gom.Command) Object.new (typeof (Gom.Command), "adapter", adapter, "sql", sql);
    }

    private Gom.CommandBuilder builder (Gom.Filter? filter) {
        var builder = (Gom.CommandBuilder) Object.new (
            typeof (Gom.CommandBuilder), "adapter", adapter, "resource-type", typeof (Record)
        );
        if (filter != null) {
            builder.filter = filter;
        }
        return builder;
    }

    private int64 number (string sql) throws Error {
        var query = command (sql);
        Gom.Cursor cursor;
        query.execute (out cursor);
        return cursor.next () ? cursor.get_column_int64 (0) : 0;
    }

    private void transaction (Job job) throws Error {
        adapter.execute_sql ("BEGIN");
        try {
            job ();
            adapter.execute_sql ("COMMIT");
        } catch (Error e) {
            adapter.execute_sql ("ROLLBACK");
            throw e;
        }
    }

    private void set_up () throws Error {
        // Before anything is in it: what SQLite creates beside the file takes its mode
        FileUtils.chmod (path, 0600);
        adapter.execute_sql ("PRAGMA secure_delete = ON");
        adapter.execute_sql ("PRAGMA journal_mode = WAL");
        adapter.execute_sql ("PRAGMA synchronous = NORMAL");

        if (number ("PRAGMA user_version") == 0) {
            transaction (() => {
                adapter.execute_sql (
                    "CREATE TABLE IF NOT EXISTS notifications (id INTEGER PRIMARY KEY AUTOINCREMENT, \"time\" INTEGER NOT NULL, "
                    + "\"notification-id\" INTEGER, \"replaces-id\" INTEGER, sender TEXT, \"desktop-id\" TEXT NOT NULL, "
                    + "\"app-name\" TEXT, \"app-icon\" TEXT, summary TEXT, body TEXT, \"image-path\" TEXT, "
                    + "\"has-temp-file\" INTEGER, actions TEXT, urgency INTEGER NOT NULL DEFAULT 1, category TEXT, "
                    + "resident INTEGER, \"suppress-sound\" INTEGER, sound TEXT, "
                    + "\"expire-timeout\" INTEGER NOT NULL DEFAULT -1, \"badge-icon\" TEXT)"
                );
                foreach (unowned var index in INDEXES) {
                    adapter.execute_sql (index);
                }
                adapter.execute_sql ("PRAGMA user_version = 1");
            });
        }

        import_legacy ();
    }

    // The list kept by earlier versions, in the cache directory; read once
    private void import_legacy () {
        var old = legacy_path ();
        if (!FileUtils.test (old, FileTest.EXISTS)) {
            return;
        }

        try {
            var key = new KeyFile ();
            key.set_list_separator (';');
            key.load_from_file (old, KeyFileFlags.NONE);
            transaction (() => {
                foreach (unowned var group in key.get_groups ()) {
                    Record record;
                    try {
                        record = read_group (key, group);
                    } catch (KeyFileError e) {
                        warning ("A saved notification cannot be read: %s", e.message);
                        continue;
                    }
                    builder (null).build_insert (record).execute (null);
                }
            });
            trim_all ();
            // A commit leaves the log unsynced, and this file is the only other copy. A checkpoint syncs both
            if (number ("PRAGMA wal_checkpoint(FULL)") != 0) {
                throw new IOError.BUSY ("The history could not be written out");
            }
            FileUtils.unlink (old);
        } catch (Error e) {
            warning ("The earlier notification list cannot be imported: %s", e.message);
        }
    }

    private static Record read_group (KeyFile key, string group) throws KeyFileError {
        var n = new Notification (
            "",
            key.get_string (group, "AppName"),
            key.get_string (group, "AppIcon"),
            key.get_string (group, "Summary"),
            key.get_string (group, "Body"),
            key.get_string (group, "Image"),
            key.get_string_list (group, "Actions"),
            key.get_string (group, "DesktopID"),
            key.get_int64 (group, "UnixTime"),
            key.get_uint64 (group, "ReplacesID"),
            key.get_string (group, "Sender"),
            key.get_boolean (group, "HasTempFile")
        );
        // Added later: a file from before them must still load
        if (key.has_key (group, "ID")) {
            n.notification_id = (uint32) key.get_uint64 (group, "ID");
        }
        if (key.has_key (group, "Urgency")) {
            n.urgency = key.get_integer (group, "Urgency");
        }
        if (key.has_key (group, "Category")) {
            n.category = key.get_string (group, "Category");
        }
        if (key.has_key (group, "Resident")) {
            n.resident = key.get_boolean (group, "Resident");
        }
        if (key.has_key (group, "SuppressSound")) {
            n.suppress_sound = key.get_boolean (group, "SuppressSound");
        }
        if (key.has_key (group, "Sound")) {
            n.sound = key.get_string (group, "Sound");
        }
        if (key.has_key (group, "ExpireTimeout")) {
            n.expire_timeout = key.get_integer (group, "ExpireTimeout");
        }
        if (key.has_key (group, "Badge")) {
            n.badge_icon = new ThemedIcon (key.get_string (group, "Badge"));
        }
        return Record.from_notification (n);
    }

    private void delete_temp_files (Gom.Filter? filter) throws Error {
        var query = builder (filter);
        var select = query.build_select ();
        Gom.Cursor cursor;
        select.execute (out cursor);
        int image = -1, temporary = -1;
        for (uint i = 0; i < cursor.get_n_columns (); i++) {
            if (cursor.get_column_name (i) == "image-path") {
                image = (int) i;
            } else if (cursor.get_column_name (i) == "has-temp-file") {
                temporary = (int) i;
            }
        }
        while (cursor.next ()) {
            if (cursor.get_column_boolean (temporary)) {
                unowned var file = cursor.get_column_string (image);
                if (file != null && FileUtils.unlink (file) != 0 && FileUtils.test (file, FileTest.EXISTS)) {
                    warning ("Unable to delete tmpfile: %s", file);
                }
            }
        }
    }

    private static Gom.Filter equals (string property, Value value) {
        return new Gom.Filter.eq (typeof (Record), property, value);
    }

    private void delete_where (Gom.Filter? filter) throws Error {
        delete_temp_files (filter);
        builder (filter).build_delete ().execute (null);
    }

    // What was deleted is not to stay readable in the log beside the database
    private void forget_log () throws Error {
        adapter.execute_sql ("PRAGMA wal_checkpoint(TRUNCATE)");
    }

    // Reads are in functions of their own: a statement still open would keep the log from being checkpointed

    // The newest of what an application has too many of
    private Record? first_too_many (string desktop_id) throws Error {
        var app = Value (typeof (string));
        app.set_string (desktop_id);
        var sorting = (Gom.Sorting) Object.new (typeof (Gom.Sorting));
        sorting.add (typeof (Record), "time", DESCENDING);
        sorting.add (typeof (Record), "id", DESCENDING);
        var query = builder (equals ("desktop-id", app));
        query.sorting = sorting;
        query.offset = MAX_PER_APP;
        query.limit = 1;

        var select = query.build_select ();
        Gom.Cursor cursor;
        select.execute (out cursor);
        return cursor.next () ? read_row (cursor) : null;
    }

    // Deletes what an application has beyond its newest, with their pictures
    private void trim (string desktop_id) throws Error {
        var newest = first_too_many (desktop_id);
        if (newest == null) {
            return;
        }

        // That one and everything older
        var app = Value (typeof (string));
        app.set_string (desktop_id);
        var time = Value (typeof (int64));
        time.set_int64 (newest.time);
        var id = Value (typeof (int64));
        id.set_int64 (newest.id);
        delete_where (new Gom.Filter.and (
            equals ("desktop-id", app),
            new Gom.Filter.and (
                new Gom.Filter.lte (typeof (Record), "time", time),
                new Gom.Filter.or (
                    new Gom.Filter.lt (typeof (Record), "time", time),
                    new Gom.Filter.lte (typeof (Record), "id", id)
                )
            )
        ));
        forget_log ();
    }

    private string[] apps_over () throws Error {
        var query = command (
            "SELECT \"desktop-id\" FROM notifications GROUP BY \"desktop-id\" HAVING COUNT(*) > %d".printf (MAX_PER_APP)
        );
        Gom.Cursor cursor;
        query.execute (out cursor);
        string[] over = {};
        while (cursor.next ()) {
            over += cursor.get_column_string (0);
        }
        return over;
    }

    private void trim_all () throws Error {
        foreach (unowned var desktop_id in apps_over ()) {
            trim (desktop_id);
        }
    }

    /* ---- The history ---- */

    public async void add (Notification notification) throws Error {
        yield wait_until_open ();
        yield on_thread (() => {
            // Read here, so that an image written after the call is made is saved too
            builder (null).build_insert (Record.from_notification (notification)).execute (null);
            notification.row_id = number ("SELECT last_insert_rowid()");
            trim (notification.desktop_id);
        });
    }

    public async void remove (owned Notification[] notifications) throws Error {
        yield wait_until_open ();
        yield on_thread (() => {
            transaction (() => {
                foreach (unowned var notification in notifications) {
                    // Set by the job that saved it, which ran before this one
                    if (notification.row_id == 0) {
                        continue;
                    }
                    var id = Value (typeof (int64));
                    id.set_int64 (notification.row_id);
                    delete_where (equals ("id", id));
                    notification.row_id = 0;
                }
            });
            forget_log ();
        });
    }

    public async void remove_app (string desktop_id) throws Error {
        yield wait_until_open ();
        yield on_thread (() => {
            var app = Value (typeof (string));
            app.set_string (desktop_id);
            delete_where (equals ("desktop-id", app));
            forget_log ();
        });
    }

    private static async void delete_file (string file) {
        try {
            yield File.new_for_path (file).delete_async ();
        } catch (IOError.NOT_FOUND e) {
        } catch (IOError.NOT_DIRECTORY e) {
        } catch (Error e) {
            warning ("Unable to delete %s: %s", file, e.message);
        }
    }

    // Also what holds old notifications beside the history: a list that was never imported, a damaged database
    public async void clear () throws Error {
        try {
            yield wait_until_open ();
        } catch (Error e) {
            yield delete_file (legacy_path ());
            yield delete_file (path + ".broken");
            throw e;
        }
        yield on_thread (() => {
            FileUtils.unlink (legacy_path ());
            FileUtils.unlink (path + ".broken");
            delete_where (null);
            forget_log ();
        });
    }

    // Up to limit notifications, newest first; fewer means there are no more
    public async Notification[] load (Cursor from, uint limit) throws Error {
        yield wait_until_open ();
        Notification[] page = {};
        yield on_thread (() => {
            if (from.newest_id < 0) {
                trim_all ();
                from.newest_id = number ("SELECT MAX(id) FROM notifications");
            }

            var time = Value (typeof (int64));
            time.set_int64 (from.time);
            var id = Value (typeof (int64));
            id.set_int64 (from.id);
            var newest = Value (typeof (int64));
            newest.set_int64 (from.newest_id);
            // The first term lets the index on time find where the page starts
            var filter = new Gom.Filter.and (
                new Gom.Filter.lte (typeof (Record), "time", time),
                new Gom.Filter.and (
                    new Gom.Filter.or (
                        new Gom.Filter.lt (typeof (Record), "time", time),
                        new Gom.Filter.lt (typeof (Record), "id", id)
                    ),
                    new Gom.Filter.lte (typeof (Record), "id", newest)
                )
            );
            var sorting = (Gom.Sorting) Object.new (typeof (Gom.Sorting));
            sorting.add (typeof (Record), "time", DESCENDING);
            sorting.add (typeof (Record), "id", DESCENDING);
            var query = builder (filter);
            query.sorting = sorting;
            query.limit = limit;

            var select = query.build_select ();
            Gom.Cursor cursor;
            select.execute (out cursor);
            while (cursor.next ()) {
                var record = read_row (cursor);
                page += record.to_notification ();
                from.time = record.time;
                from.id = record.id;
            }
        });
        return (owned) page;
    }

    // The columns are named after the properties they hold
    private static Record read_row (Gom.Cursor cursor) {
        var record = (Record) Object.new (typeof (Record));
        var type = (ObjectClass) typeof (Record).class_ref ();
        for (uint i = 0; i < cursor.get_n_columns (); i++) {
            unowned var name = cursor.get_column_name (i);
            var value = Value (type.find_property (name).value_type);
            cursor.get_column (i, ref value);
            record.set_property (name, value);
        }
        return record;
    }
}
