/*
 * SPDX-License-Identifier: LGPL-2.1-or-later
 * SPDX-FileCopyrightText: 2026 Orbylis Desktop
 */

// One row of the history. Gom names columns after the properties, so they are spelled with hyphens ("desktop-id").
public class Notifications.Record : Gom.Resource {
    public const string TABLE = "notifications";

    public int64 id { get; set; }
    public int64 time { get; set; }
    public uint notification_id { get; set; }
    public uint replaces_id { get; set; }
    public string sender { get; set; default = ""; }
    public string desktop_id { get; set; default = ""; }
    public string app_name { get; set; default = ""; }
    public string app_icon { get; set; default = ""; }
    public string summary { get; set; default = ""; }
    public string body { get; set; default = ""; }
    public string image_path { get; set; default = ""; }
    public bool has_temp_file { get; set; }
    public string actions { get; set; default = "[]"; } // a JSON array, in order
    public int urgency { get; set; default = 1; }
    public string category { get; set; default = ""; }
    public bool resident { get; set; }
    public bool suppress_sound { get; set; }
    public string sound { get; set; default = ""; }
    public int expire_timeout { get; set; default = -1; }
    public string badge_icon { get; set; default = ""; }

    static construct {
        set_table (TABLE);
        set_primary_key ("id");
    }

    public static Record from_notification (Notification n) {
        var record = (Record) Object.new (typeof (Record));
        record.time = n.timestamp.to_unix ();
        record.notification_id = n.notification_id;
        record.replaces_id = n.replaces_id;
        record.sender = n.sender ?? "";
        record.desktop_id = n.desktop_id ?? "";
        record.app_name = n.app_name ?? "";
        record.app_icon = n.app_icon ?? "";
        record.summary = n.summary ?? "";
        record.body = n.message_body ?? "";
        record.image_path = n.image_path ?? "";
        record.has_temp_file = n.has_temp_file;
        record.actions = to_json (n.actions);
        record.urgency = n.urgency;
        record.category = n.category;
        record.resident = n.resident;
        record.suppress_sound = n.suppress_sound;
        record.sound = n.sound;
        record.expire_timeout = n.expire_timeout;
        var badge = n.badge_icon as ThemedIcon;
        record.badge_icon = badge != null ? badge.names[0] : "";
        return record;
    }

    public Notification to_notification () {
        var n = new Notification (
            "", app_name, app_icon, summary, body, image_path, from_json (actions), desktop_id, time, replaces_id, sender,
            has_temp_file
        );
        n.row_id = id;
        n.notification_id = notification_id;
        n.urgency = urgency;
        n.category = category;
        n.resident = resident;
        n.suppress_sound = suppress_sound;
        n.sound = sound;
        n.expire_timeout = expire_timeout;
        if (badge_icon != "") {
            n.badge_icon = new ThemedIcon (badge_icon);
        }
        return n;
    }

    private static string to_json (string[] values) {
        var array = new Json.Array ();
        foreach (unowned var value in values) {
            array.add_string_element (value);
        }
        var node = new Json.Node (ARRAY);
        node.set_array (array);
        return Json.to_string (node, false);
    }

    private static string[] from_json (string json) {
        string[] values = {};
        try {
            var node = Json.from_string (json);
            if (node != null && node.get_node_type () == ARRAY) {
                var array = node.get_array ();
                for (uint i = 0; i < array.get_length (); i++) {
                    values += array.get_string_element (i) ?? "";
                }
            }
        } catch (Error e) {
            warning ("Saved actions cannot be read: %s", e.message);
        }
        return values;
    }
}
