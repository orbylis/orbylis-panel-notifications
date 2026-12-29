/*
* SPDX-License-Identifier: LGPL-2.1-or-later
* SPDX-FileCopyrightText: 2015-2026 elementary, Inc. (https://elementary.io)
*/

public class Notifications.ListHeader : Granite.Bin {
    private string _app_id = "";
    public string app_id {
        get {
            return _app_id;
        }
        set {
            _app_id = value;

            if (value != null) {
                clear_btn_entry.action_target = new Variant.string (value);
            }


            if (value in headers) {
                expander.active = headers[value];
            }
        }
    }

    public string app_name { get; set; default = ""; }

    private static Gtk.CssProvider provider;
    private static Settings settings;
    private static HashTable<string, bool> headers;

    private Gtk.Button clear_btn_entry;
    private Gtk.ToggleButton expander;
    private Gtk.Image clear_btn_image;
    private Gtk.Image state_image;
    private Granite.HeaderLabel name_label;

    static construct {
        provider = new Gtk.CssProvider ();
        provider.load_from_resource ("/org/orbylis/wingpanel/notifications/ListHeader.css");
        Gtk.StyleContext.add_provider_for_display (
            Gdk.Display.get_default (),
            provider,
            Gtk.STYLE_PROVIDER_PRIORITY_APPLICATION
        );

        settings = new Settings ("org.orbylis.panel.notifications");
        headers = (HashTable<string, bool>) settings.get_value ("headers");
    }

    construct {
        state_image = new Gtk.Image.from_icon_name ("pan-end-symbolic");

        name_label = new Granite.HeaderLabel (app_name) {
            hexpand = true,
            size = H3
        };

        var expander_content = new Granite.Box (HORIZONTAL, HALF);
        expander_content.append (name_label);
        expander_content.append (state_image);

        expander = new Gtk.ToggleButton () {
            child = expander_content,
            has_frame = false,
            active = true
        };
        expander.add_css_class ("image-button");
        expander.add_css_class ("expander");

        clear_btn_image = new Gtk.Image.from_icon_name ("edit-clear-all-symbolic");
        clear_btn_image.add_css_class ("sweep-animation");

        clear_btn_entry = new Gtk.Button () {
            action_name = Wingpanel.Indicator.MESSAGES + ".clear-app",
            tooltip_text = _("Clear all %s notifications").printf (app_name),
            child = clear_btn_image,
            has_frame = false
        };

        var box = new Granite.Box (HORIZONTAL, HALF);
        box.append (expander);
        box.append (clear_btn_entry);

        margin_bottom = 3;
        margin_top = 6;
        child = box;

        // Methods, not lambdas: a lambda here would keep the header alive for ever
        expander.toggled.connect (save_expanded);
        clear_btn_entry.clicked.connect (sweep);

        expander.notify["active"].connect (show_state);
        notify["app-name"].connect (show_name);
        show_state ();
    }

    private void show_name () {
        name_label.label = app_name;
        clear_btn_entry.tooltip_text = _("Clear all %s notifications").printf (app_name);
    }

    private void show_state () {
        state_image.tooltip_text = expander.active ? _("Show less") : _("Show more");
    }

    private void save_expanded () {
        headers[app_id] = expander.active;
        settings.set_value ("headers", headers);
    }

    private void sweep () {
        clear_btn_image.add_css_class ("active");
    }
}
