
Name:           orbylis-panel-notifications
Version:        27.0
Release:        %autorelease -b 15
Summary:        Notifications indicator for the panel
License:        GPL-2.0-or-later AND GPL-3.0-or-later AND LGPL-2.1-or-later
URL:            https://github.com/orbylis/orbylis-panel-notifications
# This spec lives in the source repository; the archive is "git archive" of the released commit
Source0:        %{name}-%{version}.tar.gz

BuildRequires:  meson
BuildRequires:  gcc
BuildRequires:  vala
BuildRequires:  gettext
BuildRequires:  desktop-file-utils
BuildRequires:  libappstream-glib
BuildRequires:  sassc
BuildRequires:  git
BuildRequires:  pkgconfig(glib-2.0)
BuildRequires:  pkgconfig(gobject-2.0)
BuildRequires:  pkgconfig(granite-9)
BuildRequires:  pkgconfig(marble-core-1)
BuildRequires:  pkgconfig(json-glib-1.0)
BuildRequires:  pkgconfig(gom-1.0)
BuildRequires:  pkgconfig(gtk4)
BuildRequires:  pkgconfig(libadwaita-1)
BuildRequires:  pkgconfig(orbylispanel)
BuildRequires:  dbus-daemon
BuildRequires:  xorg-x11-server-Xvfb

%description
The panel indicator that keeps the notifications you have not dealt with and
has Do Not Disturb.

It originated at elementary OS
(https://github.com/elementary/panel-notifications) and is now maintained by
Orbylis Desktop.

%prep
%autosetup

%build
%meson 
%meson_build

%install
%meson_install
%find_lang org.orbylis.panel.notifications

%check
# as the repositories' CI runs them: a virtual X display, no accessibility bus, software rendering
export LANG=C.UTF-8 NO_AT_BRIDGE=1 GTK_A11Y=none GSK_RENDERER=cairo GSETTINGS_BACKEND=memory GDK_BACKEND=x11
export XDG_RUNTIME_DIR="$(mktemp -d)"
# the tests that decode images need glycin's sandbox, which a build root cannot start
xvfb-run -a -s '-screen 0 1280x800x24' dbus-run-session -- meson test -C %{_vpath_builddir} --print-errorlogs --timeout-multiplier 3 \
    $(meson test -C %{_vpath_builddir} --list | grep -vE ':(store|panel)$')

%files -f org.orbylis.panel.notifications.lang
%license COPYING
%{_libdir}/orbylispanel/
%{_datadir}/glib-2.0/schemas/org.orbylis.panel.notifications.gschema.xml
%{_metainfodir}/org.orbylis.panel.notifications.metainfo.xml

%changelog
%autochangelog
