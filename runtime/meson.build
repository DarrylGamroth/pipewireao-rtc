project('pipewireao-rtc', 'c', version: '0.1.0',
  license: 'MIT', meson_version: '>= 0.61',
  default_options: ['c_std=gnu11', 'warning_level=2'])

if get_option('management')
  gio_unix = dependency('gio-unix-2.0')
  json = dependency('json-c', version: '>= 0.18')
  management = executable('pipewireao-management', 'management.c',
    dependencies: [json, gio_unix], install: true)
  if get_option('tests')
    subdir('tests')
  endif
endif
install_data('LICENSE', install_dir: get_option('datadir') / 'licenses/pipewireao-rtc')

pipewire = dependency('libpipewire-ao-0.3', required: get_option('site_access'))
if pipewire.found()
  shared_module('pipewire-module-rtc-access', 'rtc-access.c',
    dependencies: [pipewire, dependency('libsystemd')], install: true,
    install_dir: get_option('libdir') / 'pipewire-ao-0.3')
endif
