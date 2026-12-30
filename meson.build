project(
    'notifications',
    'vala', 'c',
    version: '27.0',
    meson_version: '>= 0.58.0'
)

gettext_name = 'org.orbylis.panel.' + meson.project_name()
gnome = import('gnome')
i18n = import('i18n')

prefix = get_option('prefix')
libdir = prefix / get_option('libdir')

add_global_arguments(
    '-DGETTEXT_PACKAGE="@0@"'.format(gettext_name),
    language:'c'
)
add_project_arguments('-DG_LOG_DOMAIN="org.orbylis.panel.notifications"', language:'c')

gresource = gnome.compile_resources(
    'gresource',
    'data' / 'gresource.xml',
    source_dir: 'data'
)

# Gom, which keeps the history, ships no Vala binding: it is made here from its introspection data
gom_dep = dependency('gom-1.0')
gom_vapi = custom_target(
    'gom-vapi',
    output: 'gom-1.0.vapi',
    command: [
        find_program('vapigen'), '--library', 'gom-1.0', '--pkg', 'gio-2.0',
        '--metadatadir', meson.current_source_dir() / 'vapi', '--directory', '@OUTDIR@',
        gom_dep.get_variable('prefix') / 'share' / 'gir-1.0' / 'Gom-1.0.gir'
    ],
    depend_files: files('vapi/Gom-1.0.metadata')
)
gom = declare_dependency(
    dependencies: gom_dep.partial_dependency(compile_args: true, link_args: true, includes: true),
    sources: gom_vapi
)
add_project_arguments('--vapidir', meson.current_build_dir(), language: 'vala')

wingpanel_dep = dependency('orbylispanel')
wingpanel_indicatorsdir = wingpanel_dep.get_variable('indicatorsdir', pkgconfig_define: ['libdir', libdir])

config_data = configuration_data()
config_data.set('GETTEXT_PACKAGE', meson.project_name() + '-indicator')
config_data.set('LOCALEDIR', prefix / get_option('localedir'))
config_vala = configure_file(
    input: 'src/Config.vala.in',
    output: '@BASENAME@',
    configuration: config_data
)

shared_module(
    meson.project_name(),
    'src/Indicator.vala',
    'src/Widgets/NotificationsList.vala',
    'src/Widgets/ListHeader.vala',
    'src/Widgets/ListItem.vala',
    'src/Widgets/SummaryView.vala',
    'src/Widgets/Symbol.vala',
    'src/Services/NotificationsMonitor.vala',
    'src/Services/Notification.vala',
    'src/Services/Record.vala',
    'src/Services/Store.vala',
    'src/Services/AgentModel.vala',
    'src/Services/Digest.vala',
    gresource,
    config_vala,
    dependencies: [
        dependency('glib-2.0'),
        dependency('gobject-2.0'),
        dependency('gio-unix-2.0'),
        dependency('granite-9', version: '>=9.0.0'),
        dependency('gtk4', version: '>=4.22'),
        dependency('libadwaita-1'),
        dependency('marble-core-1'),
        dependency('json-glib-1.0'),
        gom,
        wingpanel_dep
    ],
    install: true,
    install_dir : wingpanel_indicatorsdir,
)

digest_test = executable(
    'digest-test',
    'tests/digest-test.vala',
    'src/Services/AgentModel.vala',
    'src/Services/Digest.vala',
    'src/Services/Notification.vala',
    config_vala,
    dependencies: [
        dependency('glib-2.0'),
        dependency('gobject-2.0'),
        dependency('gio-2.0'),
        dependency('gio-unix-2.0'),
        dependency('gdk-pixbuf-2.0'),
        dependency('gtk4'),
        dependency('marble-core-1'),
        dependency('json-glib-1.0'),
    ],
    install: false,
    build_by_default: false
)
test('digest', find_program('tests/run-digest.sh'), args: [
    digest_test,
    files('tests/echo-service.py'),
    files('data/notifications.gschema.xml'),
    files('tests/server.gschema.xml'),
], depends: digest_test, timeout: 120)

store_test = executable(
    'store-test',
    'tests/store-test.vala',
    'tests/Stall.vala',
    'src/Services/Notification.vala',
    'src/Services/Record.vala',
    'src/Services/Store.vala',
    config_vala,
    dependencies: [
        dependency('glib-2.0'),
        dependency('gobject-2.0'),
        dependency('gio-2.0'),
        dependency('gio-unix-2.0'),
        dependency('gdk-pixbuf-2.0'),
        dependency('gtk4'),
        dependency('json-glib-1.0'),
        gom,
    ],
    vala_args: ['--pkg=posix'],
    build_by_default: false
)
test('store', store_test, timeout: 120)

# The indicator and its popover. Needs a display (exits 77 without one) and a bus of its own, which it starts
if find_program('dbus-daemon', required: false).found()
    panel_test = executable(
        'panel-test',
        'tests/panel-test.vala',
        'src/Indicator.vala',
        'src/Widgets/NotificationsList.vala',
        'src/Widgets/ListHeader.vala',
        'src/Widgets/ListItem.vala',
        'src/Widgets/SummaryView.vala',
        'src/Widgets/Symbol.vala',
        'src/Services/NotificationsMonitor.vala',
        'src/Services/Notification.vala',
        'src/Services/Record.vala',
        'src/Services/Store.vala',
        'src/Services/AgentModel.vala',
        'src/Services/Digest.vala',
        gresource,
        config_vala,
        dependencies: [
            dependency('glib-2.0'),
            dependency('gobject-2.0'),
            dependency('gio-unix-2.0'),
            dependency('granite-9', version: '>=9.0.0'),
            dependency('gtk4', version: '>=4.22'),
            dependency('libadwaita-1'),
            dependency('marble-core-1'),
            dependency('json-glib-1.0'),
            gom,
            wingpanel_dep
        ],
        vala_args: ['--pkg=posix'],
        build_by_default: false
    )
    test('panel', find_program('tests/run-digest.sh'), args: [
        panel_test,
        files('tests/echo-service.py'),
        files('data/notifications.gschema.xml'),
        files('tests/server.gschema.xml'),
        files('tests/keybindings.gschema.xml'),
    ], depends: panel_test, timeout: 120)
endif

gnome.post_install (glib_compile_schemas: true)

subdir('data')
subdir('po')
