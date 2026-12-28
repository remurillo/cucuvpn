import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import '../daemon_client.dart';
import '../i18n.dart';
import '../theme.dart';
import '../vpn_state.dart';
import '../widgets.dart';
import 'help_screen.dart' show openExternal;
import 'update_ui.dart';
import 'home.dart' show appVersion, cucuSoftwareUrl;
import 'legal_screen.dart';

class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key, required this.state});
  final AppState state;

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  AppState get s => widget.state;

  File get _autostartFile {
    final home = Platform.environment['HOME'] ?? '';
    final cfg = Platform.environment['XDG_CONFIG_HOME'] ?? p.join(home, '.config');
    return File(p.join(cfg, 'autostart', 'com.cucuvpn.app.desktop'));
  }

  bool get _autostart => _autostartFile.existsSync();

  Future<void> _setAutostart(bool v) async {
    if (v) {
      await _autostartFile.parent.create(recursive: true);
      await _autostartFile.writeAsString('''[Desktop Entry]
Type=Application
Name=CucuVPN
Exec=/opt/cucu-vpn/cucu_vpn --minimized
Icon=cucu-vpn
X-GNOME-Autostart-enabled=true
''');
    } else if (_autostartFile.existsSync()) {
      await _autostartFile.delete();
    }
    setState(() {});
  }

  Future<void> _setKillSwitch(bool v) async {
    if (v) {
      final ok = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(tr('settings.ks_dialog_title')),
          content: Text(tr('settings.ks_dialog_body')),
          actions: [
            TextButton(onPressed: () => Navigator.pop(context, false), child: Text(tr('common.cancel'))),
            FilledButton(onPressed: () => Navigator.pop(context, true), child: Text(tr('common.activate'))),
          ],
        ),
      );
      if (ok != true) return;
    }
    await s.setOptions(killSwitch: v);
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return ListenableBuilder(
      listenable: s,
      builder: (context, _) => ListView(
        padding: const EdgeInsets.symmetric(vertical: 12),
        children: [
          CenteredContent(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SectionCard(
                  title: tr('settings.protection'),
                  subtitle: s.status.state == VpnState.unavailable
                      ? tr('settings.protection_unavailable')
                      : tr('settings.protection_subtitle'),
                  children: [
                    SwitchListTile(
                      secondary: const Icon(Icons.lock_rounded),
                      title: Text(tr('settings.ks_title')),
                      subtitle: Text(trMode('settings.ks_subtitle', s.includeMode)),
                      value: s.options.killSwitch,
                      onChanged: s.status.state == VpnState.unavailable ? null : _setKillSwitch,
                    ),
                    SwitchListTile(
                      secondary: const Icon(Icons.lan_rounded),
                      title: Text(tr('settings.lan_title')),
                      subtitle: Text(tr('settings.lan_subtitle')),
                      value: s.options.allowLan,
                      onChanged: s.status.state == VpnState.unavailable ? null : (v) => s.setOptions(allowLan: v),
                    ),
                    ListTile(
                      leading: const Icon(Icons.verified_rounded),
                      title: Text(tr('settings.leaks_title')),
                      subtitle: Text(tr('settings.leaks_subtitle')),
                    ),
                  ],
                ),
                SectionCard(
                  title: tr('settings.connection'),
                  children: [
                    SwitchListTile(
                      secondary: const Icon(Icons.bolt_rounded),
                      title: Text(tr('settings.autoconnect')),
                      subtitle: Text(tr('settings.autoconnect_subtitle')),
                      value: s.autoConnect,
                      onChanged: s.setAutoConnect,
                    ),
                    SwitchListTile(
                      secondary: const Icon(Icons.login_rounded),
                      title: Text(tr('settings.autostart')),
                      subtitle: Text(tr('settings.autostart_subtitle')),
                      value: _autostart,
                      onChanged: _setAutostart,
                    ),
                    SwitchListTile(
                      secondary: const Icon(Icons.minimize_rounded),
                      title: Text(tr('settings.background')),
                      subtitle: Text(tr('settings.background_subtitle')),
                      value: s.closeToBackground,
                      onChanged: s.setCloseToBackgroundPref,
                    ),
                  ],
                ),
                SectionCard(
                  title: tr('settings.theme'),
                  subtitle: tr('settings.theme_subtitle'),
                  children: [
                    RadioGroup<ThemeChoice>(
                      groupValue: s.theme,
                      onChanged: (v) {
                        if (v != null) s.setTheme(v);
                      },
                      child: Column(
                        children: [
                          for (final choice in ThemeChoice.values)
                            RadioListTile<ThemeChoice>(
                              value: choice,
                              title: Text(choice.label),
                              subtitle: Text(choice.description),
                            ),
                        ],
                      ),
                    ),
                  ],
                ),
                SectionCard(
                  title: tr('settings.accent'),
                  subtitle: tr('settings.accent_subtitle'),
                  padding: const EdgeInsets.all(16),
                  children: [
                    Wrap(
                      spacing: 10,
                      runSpacing: 10,
                      children: [
                        for (final a in accents)
                          InkWell(
                            borderRadius: BorderRadius.circular(24),
                            onTap: () => s.setAccent(a),
                            child: Container(
                              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                              decoration: BoxDecoration(
                                color: s.accent.id == a.id ? a.color.withValues(alpha: 0.22) : scheme.surfaceContainerLow,
                                borderRadius: BorderRadius.circular(24),
                                border: Border.all(
                                  color: s.accent.id == a.id ? a.color : scheme.outlineVariant.withValues(alpha: 0.4),
                                  width: s.accent.id == a.id ? 1.8 : 1,
                                ),
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Container(width: 14, height: 14, decoration: BoxDecoration(color: a.color, shape: BoxShape.circle)),
                                  const SizedBox(width: 8),
                                  Text(a.label),
                                ],
                              ),
                            ),
                          ),
                      ],
                    ),
                  ],
                ),
                SectionCard(
                  title: tr('settings.language_section'),
                  subtitle: tr('settings.language_subtitle'),
                  padding: const EdgeInsets.all(16),
                  children: [_LanguagePicker(state: s)],
                ),
                const UpdateSettingsCard(),
                SectionCard(
                  title: tr('settings.about'),
                  children: [
                    ListTile(
                      leading: const Icon(Icons.info_outline_rounded),
                      title: Text('CucuVPN $appVersion'),
                      subtitle: Text(tr('settings.split_method', {
                        'method': switch (s.status.splitMode) {
                          'net_cls' => tr('settings.split_netcls'),
                          'cgroup2' => tr('settings.split_cgroup2'),
                          _ => tr('settings.split_service'),
                        },
                      })),
                    ),
                    ListTile(
                      leading: const Icon(Icons.language_rounded),
                      title: Text(tr('settings.web')),
                      subtitle: const Text('cucusoftware.com'),
                      trailing: const Icon(Icons.open_in_new_rounded, size: 18),
                      onTap: () => openExternal(cucuSoftwareUrl),
                    ),
                    ListTile(
                      leading: const Icon(Icons.gavel_rounded),
                      title: Text(tr('settings.legal')),
                      subtitle: Text(tr('settings.legal_subtitle')),
                      trailing: const Icon(Icons.chevron_right_rounded),
                      onTap: () => LegalScreen.open(context),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// Selector de idioma: integrados (es, en) y los `idiomas/*.conf` que añada el usuario.
class _LanguagePicker extends StatelessWidget {
  const _LanguagePicker({required this.state});
  final AppState state;

  void _snack(BuildContext context, String text) {
    if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }

  @override
  Widget build(BuildContext context) {
    final i18n = CucuI18n.instance;
    final langs = i18n.availableLanguages;
    final valid = {CucuI18n.autoCode, for (final l in langs) l.code};
    final current = valid.contains(i18n.selectedCode) ? i18n.selectedCode : CucuI18n.defaultCode;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        DropdownButtonFormField<String>(
          key: ValueKey('idioma-$current-${langs.length}'),
          initialValue: current,
          isExpanded: true,
          decoration: InputDecoration(
            labelText: tr('settings.language_label'),
            prefixIcon: const Icon(Icons.translate_rounded, size: 19),
            isDense: true,
            border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
          ),
          items: [
            DropdownMenuItem(value: CucuI18n.autoCode, child: Text(tr('settings.language_auto'))),
            for (final l in langs)
              DropdownMenuItem(
                value: l.code,
                child: Text(
                  l.isExternal
                      ? '${l.nativeName} (${l.code}.conf · ${tr('settings.language_external_badge')})'
                      : '${l.nativeName} (${l.code}.conf)',
                  overflow: TextOverflow.ellipsis,
                ),
              ),
          ],
          onChanged: (v) {
            if (v != null) state.setLanguageCode(v);
          },
        ),
        const SizedBox(height: 12),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            OutlinedButton.icon(
              onPressed: () async {
                try {
                  final file = await i18n.exportTemplateFile();
                  if (context.mounted) _snack(context, tr('settings.language_exported', {'path': file.path}));
                } catch (e) {
                  if (context.mounted) _snack(context, '$e');
                }
              },
              icon: const Icon(Icons.note_add_outlined, size: 17),
              label: Text(tr('settings.language_export_btn')),
            ),
            if (i18n.userIdiomasDir != null)
              OutlinedButton.icon(
                onPressed: () async {
                  final dir = i18n.userIdiomasDir!;
                  await dir.create(recursive: true);
                  try {
                    await Process.start('xdg-open', [dir.path], mode: ProcessStartMode.detached);
                  } catch (_) {}
                },
                icon: const Icon(Icons.folder_open_rounded, size: 17),
                label: Text(tr('settings.language_open_dir')),
              ),
            TextButton.icon(
              onPressed: () async {
                await i18n.reloadExternalLanguages();
                // Por si el idioma elegido acaba de aparecer o de cambiar.
                state.setLanguageCode(state.languageCode);
                if (context.mounted) {
                  _snack(context, tr('settings.language_reloaded', {'count': i18n.availableLanguages.length}));
                }
              },
              icon: const Icon(Icons.refresh_rounded, size: 17),
              label: Text(tr('settings.language_reload')),
            ),
          ],
        ),
      ],
    );
  }
}
