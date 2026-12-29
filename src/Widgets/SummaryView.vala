/*
 * SPDX-License-Identifier: LGPL-2.1-or-later
 * SPDX-FileCopyrightText: 2026 Orbylis Desktop
 */

// The summary above the list: a line for each notification that needs attention, each with an arrow that opens it
public class Notifications.SummaryView : Granite.Bin {
    public signal void open_notification (Notification notification);

    public Digest digest { get; construct; }

    private Gtk.Box rows_box;
    private Gtk.Label note;
    private bool dirty = false; // what is on the card is behind the digest

    public SummaryView (Digest digest) {
        Object (digest: digest);
    }

    construct {
        rows_box = new Gtk.Box (VERTICAL, 6);

        note = new Gtk.Label ("") {
            wrap = true,
            max_width_chars = 40,
            xalign = 0
        };
        note.add_css_class (Granite.STYLE_CLASS_SMALL_LABEL);
        note.add_css_class (Granite.CssClass.DIM);

        var box = new Gtk.Box (VERTICAL, 6) {
            margin_start = 12,
            margin_end = 9,
            margin_top = 9,
            margin_bottom = 9
        };
        box.append (rows_box);
        box.append (note);

        // A card inset like the notifications below it
        var card = new Granite.Bin () {
            child = box,
            margin_start = 12,
            margin_end = 12,
            margin_top = 9,
            margin_bottom = 6
        };
        card.add_css_class (Granite.CssClass.CARD);

        child = card;

        digest.changed.connect (update);
        map.connect (rebuild);
        update ();
    }

    // With the panel closed only whether there is anything to show is noted
    private void update () {
        dirty = true;
        visible = digest.active && (digest.rows.length > 0 || digest.message != "" || digest.updating);
        if (get_mapped ()) {
            rebuild ();
        }
    }

    private void rebuild () {
        if (!dirty) {
            return;
        }
        dirty = false;

        Gtk.Widget? old;
        while ((old = rows_box.get_first_child ()) != null) {
            rows_box.remove (old);
        }
        foreach (unowned var row in digest.rows.data) {
            rows_box.append (build_row (row));
        }

        string[] notes = {};
        if (digest.message != "") {
            notes += digest.message;
        } else if (digest.updating) {
            notes += digest.rows.length == 0 ? _("Reading your notifications…") : _("Updating…");
        }
        if (digest.origin != "" && digest.rows.length > 0) {
            notes += digest.origin;
        }
        if (digest.omitted > 0 && digest.rows.length > 0) {
            notes += ngettext (
                "%d older notification is not included.", "%d older notifications are not included.", digest.omitted
            ).printf (digest.omitted);
        }
        note.label = string.joinv ("\n", notes);
        note.visible = notes.length > 0;
    }

    private Gtk.Widget build_row (SummaryRow row) {
        var label = new Gtk.Label (row.text) {
            wrap = true,
            wrap_mode = WORD_CHAR,
            max_width_chars = 36,
            xalign = 0,
            hexpand = true
        };
        if (row.notification == null && digest.rows.length > 1) {
            // "The rest can wait": set apart from what needs attention
            label.add_css_class (Granite.CssClass.DIM);
        }

        var box = new Gtk.Box (HORIZONTAL, 9);
        box.append (label);

        var notification = row.notification;
        if (notification != null) {
            var button = new Gtk.Button.from_icon_name ("go-next-symbolic") {
                valign = CENTER,
                tooltip_text = _("Open %s").printf (notification.app_name)
            };
            button.add_css_class (Granite.STYLE_CLASS_FLAT);
            button.update_property_value ({ Gtk.AccessibleProperty.DESCRIPTION }, { row.text });
            button.clicked.connect (() => open_notification (notification));
            box.append (button);
        }
        return box;
    }
}
