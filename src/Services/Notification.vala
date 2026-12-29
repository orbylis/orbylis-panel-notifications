/*-
 * Copyright (c) 2015 Wingpanel Developers (http://launchpad.net/wingpanel)
 *
 * This program is free software: you can redistribute it and/or modify
 * it under the terms of the GNU Library General Public License as published by
 * the Free Software Foundation, either version 2.1 of the License, or
 * (at your option) any later version.
 *
 * This program is distributed in the hope that it will be useful,
 * but WITHOUT ANY WARRANTY; without even the implied warranty of
 * MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
 * GNU Library General Public License for more details.
 *
 * You should have received a copy of the GNU Library General Public License
 * along with this program.  If not, see <http://www.gnu.org/licenses/>.
 */

public class Notifications.Notification : Object {
    public enum CloseReason { // Matches enum in org.orbylis.notifications
        EXPIRED = 1,
        DISMISSED = 2,
        CLOSE_NOTIFICATION_CALL = 3,
        UNDEFINED = 4
    }

    public const string DEFAULT_ACTION_NAME = "default";
    public const string DESKTOP_ID_EXT = ".desktop";

    public GLib.Icon badge_icon { get; construct set; }
    public uint32 server_id { get; construct set; default = 0; } // 0 means the notification is outdated i.e. not present in the server anymore

    public bool has_temp_file { get; private set; }
    public GLib.DateTime timestamp { get; private set; }
    public string[] actions { get; private set; }
    public string app_icon { get; private set; }
    public string app_name { get; private set; }
    public string? default_action { get; private set; default = null; }
    public string desktop_id { get; private set; }
    public string image_path { get; private set; default = ""; }
    public string message_body { get; private set; }
    public string sender { get; private set; }
    public string summary { get; private set; }
    public uint32 replaces_id { get; private set; }
    // The id the server gave it; unlike server_id it is kept when the notification is closed
    public uint32 notification_id { get; set; default = 0; }
    // Its row in the history; 0 when it is not saved there
    public int64 row_id { get; set; default = 0; }

    // Hints the sender gave, kept for the summary
    public int urgency { get; set; default = 1; } // 0 low, 1 normal, 2 critical
    public string category { get; set; default = ""; }
    public bool resident { get; set; default = false; }
    public bool suppress_sound { get; set; default = false; }
    public string sound { get; set; default = ""; } // the sound's name or file
    public int expire_timeout { get; set; default = -1; } // ms; -1 is the server's choice, 0 never

    private DesktopAppInfo? app_info; // looked up only when needed for one read from the history
    private Variant? pending_image = null; // as it was sent, until write_image () has put it in a file

    public bool has_pending_image { get { return pending_image != null; } }

    // The row's pictures as they were read, so that scrolling back does not read them again
    public Gdk.Texture? picture { get; set; default = null; }
    public Gdk.Texture? file_icon { get; set; default = null; }

    private enum Column {
        APP_NAME = 0,
        REPLACES_ID,
        APP_ICON,
        SUMMARY,
        BODY,
        ACTIONS,
        HINTS,
        EXPIRE_TIMEOUT,
        COUNT
    }

    // Shown at 48 pixels: senders attach whole photographs, which take long to compress
    private const int MAX_IMAGE_SIZE = 512;

    private const string X_CANONICAL_PRIVATE_KEY = "x-canonical-private-synchronous";
    private const string DESKTOP_ENTRY_KEY = "desktop-entry";
    private const string FALLBACK_DESKTOP_ID = "gala-other" + DESKTOP_ID_EXT;

    public Notification (
        string _internal_id, string _app_name, string _app_icon, string _summary, string _message_body, string _image_path,
        string[] _actions, string _desktop_id, int64 _unix_time, uint64 _replaces_id, string _sender, bool _has_temp_file
    ) {
        app_name = _app_name;
        app_icon = _app_icon;
        summary = _summary;
        message_body = _message_body;
        image_path = _image_path;
        replaces_id = (uint32) _replaces_id;
        sender = _sender;

        actions = _actions;
        if (actions[0] == DEFAULT_ACTION_NAME) {
            //FIXME: server_id not saved??
            default_action = server_id.to_string () + "." + DEFAULT_ACTION_NAME;
        }

        timestamp = new GLib.DateTime.from_unix_local (_unix_time);

        desktop_id = _desktop_id;

        has_temp_file = _has_temp_file;
    }

    public Notification.from_message (DBusMessage message, uint32 _id) {
        var body = message.get_body ();

        app_name = get_string (body, Column.APP_NAME);
        summary = get_string (body, Column.SUMMARY);
        message_body = get_string (body, Column.BODY);
        var hints = body.get_child_value (Column.HINTS);
        replaces_id = get_uint32 (body, Column.REPLACES_ID);
        server_id = _id;
        notification_id = _id;
        expire_timeout = body.get_child_value (Column.EXPIRE_TIMEOUT).get_int32 ();

        var urgency_hint = hints.lookup_value ("urgency", VariantType.BYTE);
        if (urgency_hint != null) {
            urgency = urgency_hint.get_byte ();
        }
        category = lookup_string (hints, "category");
        resident = lookup_bool (hints, "resident");
        suppress_sound = lookup_bool (hints, "suppress-sound");
        sound = lookup_string (hints, "sound-name");
        if (sound == "") {
            sound = lookup_string (hints, "sound-file");
        }
        sender = message.get_sender ();

        actions = body.get_child_value (Column.ACTIONS).dup_strv ();
        if (actions[0] == DEFAULT_ACTION_NAME) {
            default_action = _id.to_string () + "." + DEFAULT_ACTION_NAME;
        }

        timestamp = new GLib.DateTime.now_local ();

        desktop_id = lookup_string (hints, DESKTOP_ENTRY_KEY);
        if (desktop_id != null && desktop_id != "") {
            if (!desktop_id.has_suffix (DESKTOP_ID_EXT)) {
                desktop_id += DESKTOP_ID_EXT;
            }

            app_info = new DesktopAppInfo (desktop_id);
        }

        app_icon = get_string (body, Column.APP_ICON);
        if (app_icon == "" && app_info != null) {
            app_icon = app_info.get_icon ().to_string ();
        }

        // GLib.Notification.set_icon ()
        if ((image_path = lookup_string (hints, "image-path")) != "" || (image_path = lookup_string (hints, "image_path")) != "") {
            // Ensure we're not being sent symbolic badge icons
            image_path = image_path.replace ("-symbolic", "");

            // GLib.Notification also sends icon names via this hint
            if (Gtk.IconTheme.get_for_display (Gdk.Display.get_default ()).has_icon (image_path) && image_path != app_icon) {
                badge_icon = new ThemedIcon (image_path);
            }

            var is_a_path = image_path.has_prefix ("/") || image_path.has_prefix ("file://");
            if (badge_icon != null || !is_a_path) {
                image_path = "";
            }
        }

        // Raw image data sent within a variant; turning it into a file is left to write_image ()
        foreach (unowned var hint in new string[] { "image-data", "image_data", "icon_data" }) {
            var image = hints.lookup_value (hint, null);
            if (image != null && image.get_type_string () == "(iiibiiay)") {
                pending_image = image;
                break;
            }
        }

        if (app_info != null) {
            app_name = app_info.get_display_name ();
        } else {
            desktop_id = FALLBACK_DESKTOP_ID;
            app_info = new DesktopAppInfo (desktop_id);
            app_name = _("Other");
        }
    }

    private string get_string (Variant tuple, int column) {
        var child = tuple.get_child_value (column);
        return child.dup_string ();
    }

    private uint32 get_uint32 (Variant tuple, int column) {
        var child = tuple.get_child_value (column);
        return child.get_uint32 ();
    }

    private bool lookup_bool (Variant tuple, string key) {
        var child = tuple.lookup_value (key, VariantType.BOOLEAN);
        return child != null && child.get_boolean ();
    }

    private string lookup_string (Variant tuple, string key) {
        var child = tuple.lookup_value (key, null);

        if (child == null || !child.is_of_type (VariantType.STRING)) {
            return "";
        }

        return child.dup_string ();
    }

    // Tests hold a write open with this, to do things while it is going on; called on the writing thread
    [CCode (has_target = false)]
    public delegate void WriteHook (Notification written);
    public static WriteHook? write_hook = null;

    // Shrinking and compressing a photograph takes long, so it happens on a thread of its own
    public async void write_image () {
        if (pending_image == null) {
            return;
        }
        var image = pending_image;
        var context = MainContext.ref_thread_default ();
        SourceFunc resume = write_image.callback;
        string? file = null;
        new Thread<void> ("notification-image", () => {
            if (write_hook != null) {
                write_hook (this);
            }
            var pixbuf = read_pixbuf (image);
            if (pixbuf != null) {
                file = store_pixbuf (pixbuf);
            }
            var idle = new IdleSource ();
            idle.set_priority (Priority.DEFAULT);
            idle.set_callback (() => resume ());
            idle.attach (context);
        });
        yield;

        pending_image = null;
        if (file != null) {
            image_path = file;
            has_temp_file = true;
        }
    }

    private static Gdk.Pixbuf? read_pixbuf (Variant img) {
        int width = img.get_child_value (0).get_int32 ();
        int height = img.get_child_value (1).get_int32 ();
        int rowstride = img.get_child_value (2).get_int32 ();
        bool has_alpha = img.get_child_value (3).get_boolean ();
        int bits_per_sample = img.get_child_value (4).get_int32 ();
        var data = img.get_child_value (6);

        // What a sender claims must fit what was sent
        int channels = has_alpha ? 4 : 3;
        if (bits_per_sample != 8 || width <= 0 || height <= 0 || rowstride < (int64) width * channels
            || data.n_children () < (int64) rowstride * (height - 1) + (int64) width * channels) {
            return null;
        }

        unowned uint8[] raw = (uint8[]) data.get_data ();
        var pixbuf = new Gdk.Pixbuf.with_unowned_data (raw, Gdk.Colorspace.RGB,
            has_alpha, bits_per_sample, width, height, rowstride, null);

        var largest = int.max (width, height);
        if (largest > MAX_IMAGE_SIZE) {
            return pixbuf.scale_simple (
                int.max (1, width * MAX_IMAGE_SIZE / largest),
                int.max (1, height * MAX_IMAGE_SIZE / largest),
                Gdk.InterpType.BILINEAR
            );
        }

        // Copied to be independent of the message's buffer
        return pixbuf.copy ();
    }

    private static string? make_temp_file (string tmpl) {
        FileIOStream iostream;
        try {
            File file = File.new_tmp (tmpl, out iostream);
            return file.get_path ();
        } catch (Error e) {
            return null;
        }
    }

    public void launch (Gdk.AppLaunchContext context) throws Error {
        if (app_info == null) {
            app_info = new DesktopAppInfo (desktop_id);
        }
        if (app_info == null) {
            throw new IOError.NOT_FOUND ("No application %s", desktop_id);
        }
        app_info.launch (null, context);
        server_id = 0;
    }

    private static string? store_pixbuf (Gdk.Pixbuf pixbuf) {
        string? tmpfile = make_temp_file ("wingpanel-XXXXXX.png");
        if (tmpfile != null) {
            try {
                if (pixbuf.save (tmpfile, "png", null)) {
                    return tmpfile;
                }
            } catch (Error e) {
                critical ("Unable to cache image: %s", e.message);
                var file = File.new_for_path (tmpfile);
                try {
                    file.delete ();
                } catch (Error e) {
                    critical ("Unable to delete tmpfile: %s", tmpfile);
                }
            }
        }
        return null;
    }

    public static int compare (Notification self, Notification other) {
        return other.timestamp.compare (self.timestamp);
    }
}
