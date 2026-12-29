/*
* SPDX-License-Identifier: LGPL-2.1-or-later
* SPDX-FileCopyrightText: 2015-2025 elementary, Inc. (https://elementary.io)
*/

public class Notifications.Indicator : Wingpanel.Indicator {
    public const int MAX_PER_APP = Store.MAX_PER_APP;

    // How much of the history is added to the list in one change to it
    public const int CHUNK = 200;

    private const string CHILD_SCHEMA_ID = "org.orbylis.notifications.applications";
    private const string KEYBINDING_SCHEMA = "org.orbylis.panel.keybindings";
    private const string REMEMBER_KEY = "remember";

    private static GLib.HashTable<string, GLib.DateTime> app_datetime;
    private static GLib.Settings? keybinding_settings;
    private Gee.HashMap<string, Settings> app_settings_cache;
    private GLib.Settings notify_settings;
    private SimpleActionGroup action_group;
    private Store store;
    private GLib.Settings panel_settings;

    // How many of the list's notifications each application has
    private HashTable<string, uint> app_counts = new HashTable<string, uint> (str_hash, str_equal);
    // The ones the server still has, by its id
    private HashTable<uint, Notification> live = new HashTable<uint, Notification> (direct_hash, direct_equal);
    // Waiting, in the order they came, for a picture to be written
    private Queue<Notification> arriving = new Queue<Notification> ();
    private bool writing = false; // add_arrivals () is running
    private bool loading = true;
    private uint clears = 0;
    private GenericSet<string> cleared_apps = new GenericSet<string> (str_hash, str_equal); // while loading

    private GLib.ListStore list_store;
    private Gtk.SortListModel sort_list_model;
    private NotificationsIndicator.Symbol? dynamic_icon = null;
    private NotificationsList nlist;
    private NotificationsMonitor monitor;
    private Digest digest;
    private DBusProxy? power = null;

    public Indicator () {
        Object (
            code_name: Wingpanel.Indicator.MESSAGES,
            visible: true
        );
    }

    static construct {
        if (SettingsSchemaSource.get_default ().lookup (KEYBINDING_SCHEMA, true) != null) {
            keybinding_settings = new GLib.Settings (KEYBINDING_SCHEMA);
        }

        app_datetime = new GLib.HashTable<string, GLib.DateTime> (str_hash, str_equal);
    }

    construct {
        GLib.Intl.bindtextdomain (Notifications.GETTEXT_PACKAGE, Notifications.LOCALEDIR);
        GLib.Intl.bind_textdomain_codeset (Notifications.GETTEXT_PACKAGE, "UTF-8");

        notify_settings = new GLib.Settings ("org.orbylis.notifications");
        app_settings_cache = new Gee.HashMap<string, Settings> ();

        monitor = new NotificationsMonitor ();

        list_store = new GLib.ListStore (typeof (Notification));

        sort_list_model = new Gtk.SortListModel (list_store, new Gtk.CustomSorter ((GLib.CompareDataFunc<GLib.Object>) Notification.compare)) {
            section_sorter = new Gtk.CustomSorter ((GLib.CompareDataFunc<GLib.Object>) section_compare)
        };

        // Made here, not with the popover, so the summary is kept up while the panel is closed
        digest = new Digest (sort_list_model, new Settings ("org.orbylis.panel.notifications"));
        Marble.AiGate.get_default ().bind_property ("available", digest, "available", BindingFlags.SYNC_CREATE);
        watch_power.begin ();

        panel_settings = new GLib.Settings ("org.orbylis.panel.notifications");
        store = new Store ();
        load_history.begin ();

        var clear_all_action = new SimpleAction ("clear-all", null);
        clear_all_action.activate.connect (clear_all);

        var clear_app_action = new SimpleAction ("clear-app", VariantType.STRING);
        clear_app_action.activate.connect (clear_app);

        action_group = new SimpleActionGroup ();
        action_group.add_action (clear_all_action);
        action_group.add_action (clear_app_action);

        monitor.notification_received.connect (on_notification_received);
        monitor.notification_closed.connect (on_notification_closed);
        monitor.init.begin ((obj, res) => {
            try {
                ((NotificationsMonitor) obj).init.end (res);
            } catch (Error e) {
                critical ("Unable to monitor notifications bus: %s", e.message);
            }
        });
    }

    public override Gtk.Widget get_display_widget () {
        if (dynamic_icon == null) {
            dynamic_icon = new NotificationsIndicator.Symbol ("/org/orbylis/wingpanel/notifications/icons/notification.svg") {
                pixel_size = 24,
                tooltip_markup = _("Updating notifications…")
            };

            list_store.items_changed.connect (set_display_icon_name);

            if (keybinding_settings != null) {
                keybinding_settings.changed["panel-notifications-menu"].connect (update_tooltip);
            }

            notify_settings.changed["do-not-disturb"].connect (() => {
                set_display_icon_name ();
            });

            var gesture_click = new Gtk.GestureClick () {
                button = Gdk.BUTTON_MIDDLE
            };

            gesture_click.pressed.connect (() => {
                notify_settings.set_boolean ("do-not-disturb", !notify_settings.get_boolean ("do-not-disturb"));
                gesture_click.set_state (CLAIMED);
                gesture_click.reset ();
            });

            dynamic_icon.add_controller (gesture_click);
            if (!loading || list_store.n_items > 0) {
                set_display_icon_name ();
            }
        }

        return dynamic_icon;
    }

    public override Gtk.Widget? get_widget () {
        if (nlist == null) {
            nlist = new NotificationsList (sort_list_model, digest);
            nlist.close_popover.connect (() => close ());
            nlist.remove_notification.connect (remove_notification);
            nlist.insert_action_group (Wingpanel.Indicator.MESSAGES, action_group);
        }

        return nlist;
    }

    public override void opened () {
        digest.opened ();
    }

    public override void closed () {
        digest.closed ();
    }

    // Without UPower the computer counts as plugged in
    private async void watch_power () {
        try {
            power = yield new DBusProxy.for_bus (
                SYSTEM, NONE, null, "org.freedesktop.UPower", "/org/freedesktop/UPower", "org.freedesktop.UPower"
            );
        } catch (Error e) {
            debug ("No power service: %s", e.message);
            return;
        }
        power.g_properties_changed.connect (read_power);
        read_power ();
    }

    private void read_power () {
        var value = power.get_cached_property ("OnBattery");
        digest.on_battery = value != null && value.get_boolean ();
    }

    private void on_notification_received (DBusMessage message, uint32 id) {
        var notification = new Notification.from_message (message, id);

        string app_id = notification.desktop_id.replace (Notification.DESKTOP_ID_EXT, "");
        Settings? app_settings = app_settings_cache.get (app_id);

        var schema = SettingsSchemaSource.get_default ().lookup (CHILD_SCHEMA_ID, true);
        if (schema != null && app_settings == null && app_id != "") {
            // Below the server's own path, from its schema, so the server and this panel read the same choices
            var path = notify_settings.path + "applications/%s/".printf (app_id);
            app_settings = new Settings.full (schema, null, path);
            app_settings_cache.set (app_id, app_settings);
        }

        if (app_settings == null || app_settings.get_boolean (REMEMBER_KEY)) {
            live[notification.server_id] = notification;
            if (arriving.is_empty () && !notification.has_pending_image) {
                add_entry (notification);
            } else {
                arriving.push_tail (notification);
                if (!writing) {
                    add_arrivals.begin ();
                }
            }
        }
    }

    private async void add_arrivals () {
        writing = true;
        unowned Notification? next;
        while ((next = arriving.peek_head ()) != null) {
            var notification = next;
            yield notification.write_image ();
            if (arriving.peek_head () == notification) {
                arriving.pop_head ();
                add_entry (notification);
            } else if (notification.has_temp_file) {
                // Cleared while its picture was being written
                File.new_for_path (notification.image_path).delete_async.begin ();
            }
        }
        writing = false;
    }

    private void add_entry (Notification notification) {
        note_arrivals ({ notification });
        list_store.append (notification);
        store.add.begin (notification, (object, result) => {
            try {
                store.add.end (result);
            } catch (Error e) {
                warning ("A notification is not saved: %s", e.message);
            }
        });
        trim (notification.desktop_id);
    }

    // Takes from the list what the history drops as it saves: all but an application's newest
    private void trim (string app_id) {
        if (app_counts[app_id] <= MAX_PER_APP) {
            return;
        }

        var of_app = new GenericArray<Notification> ();
        for (uint i = 0; i < list_store.n_items; i++) {
            var notification = (Notification) list_store.get_item (i);
            if (notification.desktop_id == app_id) {
                of_app.add (notification);
            }
        }
        // The history's order: by time, then by when saved, which for one not saved yet is still to come
        of_app.sort_with_data ((a, b) => {
            var order = a.timestamp.compare (b.timestamp);
            if (order != 0) {
                return order;
            }
            int64 first = a.row_id == 0 ? int64.MAX : a.row_id;
            int64 second = b.row_id == 0 ? int64.MAX : b.row_id;
            return first == second ? 0 : (first < second ? -1 : 1);
        });

        var gone = new GenericSet<Notification> (direct_hash, direct_equal);
        for (int i = 0; i < of_app.length - MAX_PER_APP; i++) {
            gone.add (of_app[i]);
        }
        remove_from_list (gone);
    }

    private void forget_live (Notification notification) {
        if (live[notification.server_id] == notification) {
            live.remove (notification.server_id);
        }
    }

    // What the list needs to know about new items before they are in it: how their applications sort, how many
    // each has, and that their groups have a saved state
    private void note_arrivals (Notification[] notifications) {
        var moved = false;
        HashTable<string, bool>? headers = null;
        var new_header = false;
        foreach (unowned var notification in notifications) {
            unowned var app_id = notification.desktop_id;
            unowned GLib.DateTime? time = app_datetime[app_id];
            var count = app_counts[app_id];
            if (time == null || time.compare (notification.timestamp) < 0) {
                // Only an application already in the list has to be sorted again
                moved = moved || count > 0;
                app_datetime[app_id] = notification.timestamp;
            }

            if (count == 0) {
                if (headers == null) {
                    headers = (HashTable<string, bool>) panel_settings.get_value ("headers");
                }
                if (!(app_id in headers)) {
                    headers[app_id] = true;
                    new_header = true;
                }
            }
            app_counts[app_id] = count + 1;
        }

        if (new_header) {
            panel_settings.set_value ("headers", headers);
        }
        if (moved) {
            sort_list_model.section_sorter.changed (DIFFERENT);
        }
    }

    // Newest first, one change to the list for each page, with room for the panel to draw in between
    private async void load_history () {
        var from = new Store.Cursor ();
        var clears_before = clears;
        try {
            while (true) {
                var page = yield store.load (from, CHUNK);
                if (clears != clears_before) {
                    break;
                }

                Notification[] wanted = {};
                foreach (unowned var notification in page) {
                    if (!(notification.desktop_id in cleared_apps)) {
                        wanted += notification;
                    }
                }
                if (wanted.length > 0) {
                    note_arrivals (wanted);
                    list_store.splice (list_store.n_items, 0, (Object[]) wanted);
                }

                if (page.length < CHUNK) {
                    break;
                }
                Idle.add (load_history.callback);
                yield;
            }
        } catch (Error e) {
            warning ("The notification history cannot be read: %s", e.message);
        }

        loading = false;
        cleared_apps.remove_all ();
        if (dynamic_icon != null) {
            set_display_icon_name ();
        }
    }

    // Takes one from the count of its application, and its group's saved state with the last of them
    private void forget_one (string app_id, ref HashTable<string, bool>? headers) {
        var count = app_counts[app_id];
        if (count > 1) {
            app_counts[app_id] = count - 1;
            return;
        }

        app_counts.remove (app_id);
        if (headers == null) {
            headers = (HashTable<string, bool>) panel_settings.get_value ("headers");
        }
        headers.remove (app_id);
    }

    private void remove_from_store (Notification[] notifications) {
        store.remove.begin (notifications, (object, result) => {
            try {
                store.remove.end (result);
            } catch (Error e) {
                warning ("A notification is not removed from the history: %s", e.message);
            }
        });
    }

    private void remove_notification (Notification notification) {
        uint pos;
        if (!list_store.find (notification, out pos)) {
            return;
        }

        remove_from_store ({ notification });
        HashTable<string, bool>? headers = null;
        forget_one (notification.desktop_id, ref headers);
        list_store.remove (pos);
        if (headers != null) {
            panel_settings.set_value ("headers", headers);
        }
    }

    // All of them in one change to the list
    private void remove_from_list (GenericSet<Notification> gone) {
        uint first = uint.MAX, last = 0;
        for (uint i = 0; i < list_store.n_items; i++) {
            if ((Notification) list_store.get_item (i) in gone) {
                first = uint.min (first, i);
                last = i;
            }
        }
        if (first == uint.MAX) {
            return;
        }

        Object[] kept = {};
        HashTable<string, bool>? headers = null;
        for (uint i = first; i <= last; i++) {
            var notification = (Notification) list_store.get_item (i);
            if (notification in gone) {
                forget_one (notification.desktop_id, ref headers);
                forget_live (notification);
            } else {
                kept += notification;
            }
        }
        list_store.splice (first, last - first + 1, kept);
        if (headers != null) {
            panel_settings.set_value ("headers", headers);
        }
    }

    private static int section_compare (Notification a, Notification b) {
        var order = app_datetime[b.desktop_id].compare (app_datetime[a.desktop_id]);
        // Two applications heard from in the same second still have a group each
        return order != 0 ? order : strcmp (a.desktop_id, b.desktop_id);
    }

    private void on_notification_closed (uint32 id, Notification.CloseReason reason) {
        var notification = live[id];
        if (notification != null) {
            live.remove (id);
            notification.server_id = 0; // Notification is now outdated
        }
    }

    private void clear_all () {
        clears++;
        // Popped, as clear () would not let go of them
        while (arriving.pop_head () != null) {
        }
        live.remove_all ();
        store.clear.begin ((object, result) => {
            try {
                store.clear.end (result);
            } catch (Error e) {
                warning ("The history is not cleared: %s", e.message);
            }
        });
        app_counts.remove_all ();
        list_store.remove_all ();
        close ();
    }

    private void clear_app (SimpleAction action, Variant? parameter) {
        var app_id = parameter.get_string ();
        if (loading) {
            cleared_apps.add (app_id);
        }
        // Popped and put back, as delete_link () would not let go of the others
        for (var left = arriving.length; left > 0; left--) {
            var notification = arriving.pop_head ();
            if (notification.desktop_id == app_id) {
                forget_live (notification);
            } else {
                arriving.push_tail (notification);
            }
        }

        var gone = new GenericSet<Notification> (direct_hash, direct_equal);
        for (uint i = 0; i < list_store.n_items; i++) {
            var notification = (Notification) list_store.get_item (i);
            if (notification.desktop_id == app_id) {
                gone.add (notification);
            }
        }

        // Now, so that what arrives from here on stays
        store.remove_app.begin (app_id, (object, result) => {
            try {
                store.remove_app.end (result);
            } catch (Error e) {
                warning ("The history of %s is not cleared: %s", app_id, e.message);
            }
        });

        // Wait so that the header won't be removed before its animation finishes
        Timeout.add_once (600, () => {
            remove_from_list (gone);
        });
    }

    private void set_display_icon_name () {
        if (notify_settings.get_boolean ("do-not-disturb")) {
            dynamic_icon.state = NotificationsIndicator.SymbolState.DISABLED;
        } else if (list_store.n_items > 0) {
            dynamic_icon.state = NotificationsIndicator.SymbolState.ACTIVE;
        } else {
            dynamic_icon.state = NotificationsIndicator.SymbolState.NORMAL;
        }
        update_tooltip ();
    }

    private void update_tooltip () {
        var number_of_notifications = list_store.n_items;
        string[] accels = {};
        string description;
        string middle_click_label = "";

        if (keybinding_settings != null) {
            var raw_accels = keybinding_settings.get_strv ("open-menu-notifications");
            foreach (unowned string raw_accel in raw_accels) {
                if (raw_accel != "") accels += raw_accel;
            }
        }

        if (notify_settings.get_boolean ("do-not-disturb")) {
            middle_click_label += _("Middle-click to disable Do Not Disturb");
        } else {
            middle_click_label += _("Middle-click to enable Do Not Disturb");
        }

        middle_click_label = Granite.TOOLTIP_SECONDARY_TEXT_MARKUP.printf (middle_click_label);

        switch (number_of_notifications) {
            case 0:
                description = _("No notifications");
                break;
            case 1:
                description = _("1 notification");
                break;
            default:
                /// TRANSLATORS: A tooltip text for the indicator representing the number of notifications.
                /// e.g. "2 notifications from 1 app" or "5 notifications from 3 apps"
                description = _("%s from %s").printf (
                    dngettext (GETTEXT_PACKAGE, "%u notification", "%u notifications", number_of_notifications).printf (number_of_notifications),
                    dngettext (GETTEXT_PACKAGE, "%i app", "%u apps", app_counts.size ()).printf (app_counts.size ())
                );
                break;
        }

        dynamic_icon.tooltip_markup = "%s\n%s".printf (Granite.markup_accel_tooltip (accels, description), middle_click_label);
    }
}

public Wingpanel.Indicator? get_indicator (Module module, Wingpanel.ServerType server_type) {
    debug ("Activating Notifications Indicator");

    if (server_type != Wingpanel.ServerType.SESSION) {
        return null;
    }

    var indicator = new Notifications.Indicator ();
    return indicator;
}
