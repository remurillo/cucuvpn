import 'dart:io';

import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'package:material_ui/material_ui.dart';

import '../i18n.dart';
import '../widgets.dart';
import 'legal_screen.dart';

const webHelpUrl = 'https://cucusoftware.com/vpn/ayuda.html';
const webPrivacyUrl = 'https://cucusoftware.com/vpn/privacidad.html';

/// Abre una URL o carpeta con el programa del escritorio.
Future<void> openExternal(String target) async {
  try {
    await Process.start('xdg-open', [target], mode: ProcessStartMode.detached);
  } catch (_) {}
}

/// Apartados de la ayuda: el texto está en `help.<id>_title` y `help.<id>_body`.
const _sections = <(String, IconData)>[
  ('import', Icons.file_open_rounded),
  ('connect', Icons.power_settings_new_rounded),
  ('apps', Icons.call_split_rounded),
  ('targets', Icons.public_rounded),
  ('mode', Icons.swap_horiz_rounded),
  ('killswitch', Icons.lock_rounded),
  ('leaks', Icons.verified_rounded),
  ('obfuscation', Icons.shield_moon_outlined),
  ('speed', Icons.speed_rounded),
  ('language', Icons.translate_rounded),
  ('tray', Icons.notifications_rounded),
  ('uninstall', Icons.delete_outline_rounded),
  ('problems', Icons.build_rounded),
];

/// Sección Ayuda: lo mismo que la ayuda de la web, con buscador y órdenes para copiar.
class HelpScreen extends StatefulWidget {
  const HelpScreen({super.key});

  @override
  State<HelpScreen> createState() => _HelpScreenState();
}

class _HelpScreenState extends State<HelpScreen> {
  final _search = TextEditingController();
  String _query = '';

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  bool _matches(String id) {
    final q = _query.trim().toLowerCase();
    if (q.isEmpty) return true;
    return '${tr('help.${id}_title')}\n${tr('help.${id}_body')}'.toLowerCase().contains(q);
  }

  @override
  Widget build(BuildContext context) {
    final found = [for (final s in _sections) if (_matches(s.$1)) s];
    return ListView(
      padding: const EdgeInsets.symmetric(vertical: 12),
      children: [
        CenteredContent(
          maxWidth: 760,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SectionCard(
                title: tr('help.title'),
                subtitle: tr('help.subtitle'),
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
                children: [
                  TextField(
                    controller: _search,
                    onChanged: (v) => setState(() => _query = v),
                    decoration: InputDecoration(
                      prefixIcon: const Icon(Icons.search_rounded),
                      hintText: tr('help.search'),
                      border: const OutlineInputBorder(),
                      isDense: true,
                      suffixIcon: _query.isEmpty
                          ? null
                          : IconButton(
                              icon: const Icon(Icons.close_rounded),
                              onPressed: () => setState(() {
                                _search.clear();
                                _query = '';
                              }),
                            ),
                    ),
                  ),
                ],
              ),
              SectionCard(
                children: [
                  if (found.isEmpty)
                    Padding(
                      padding: const EdgeInsets.all(20),
                      child: Text(tr('help.no_results'), textAlign: TextAlign.center),
                    ),
                  for (final (id, icon) in found)
                    ExpansionTile(
                      key: ValueKey('help-$id-${_query.isNotEmpty}'),
                      leading: Icon(icon),
                      title: Text(tr('help.${id}_title')),
                      initiallyExpanded: _query.trim().isNotEmpty,
                      shape: const Border(),
                      collapsedShape: const Border(),
                      childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                      expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [HelpBody(tr('help.${id}_body'))],
                    ),
                ],
              ),
              SectionCard(
                title: tr('help.more'),
                children: [
                  ListTile(
                    leading: const Icon(Icons.menu_book_rounded),
                    title: Text(tr('help.web')),
                    subtitle: const Text(webHelpUrl),
                    trailing: const Icon(Icons.open_in_new_rounded, size: 18),
                    onTap: () => openExternal(webHelpUrl),
                  ),
                  ListTile(
                    leading: const Icon(Icons.privacy_tip_rounded),
                    title: Text(tr('help.privacy')),
                    subtitle: const Text(webPrivacyUrl),
                    trailing: const Icon(Icons.open_in_new_rounded, size: 18),
                    onTap: () => openExternal(webPrivacyUrl),
                  ),
                  ListTile(
                    leading: const Icon(Icons.gavel_rounded),
                    title: Text(tr('help.licenses')),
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
    );
  }
}

/// Texto de un apartado: párrafos, puntos «• » y órdenes «$ » con botón Copiar.
class HelpBody extends StatelessWidget {
  const HelpBody(this.text, {super.key});
  final String text;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final t = Theme.of(context).textTheme;
    final style = t.bodyMedium?.copyWith(color: scheme.onSurfaceVariant, height: 1.45);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final line in text.split('\n'))
          if (line.startsWith(r'$ '))
            _Command(line.substring(2))
          else if (line.startsWith('• '))
            Padding(
              padding: const EdgeInsets.only(bottom: 6, left: 4),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('•  ', style: style),
                  Expanded(child: Text(line.substring(2), style: style)),
                ],
              ),
            )
          else
            Padding(padding: const EdgeInsets.only(bottom: 8), child: Text(line, style: style)),
      ],
    );
  }
}

class _Command extends StatelessWidget {
  const _Command(this.command);
  final String command;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.fromLTRB(12, 4, 4, 4),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest.withValues(alpha: 0.6),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        children: [
          Expanded(
            child: SelectableText(
              command,
              style: TextStyle(fontFamily: 'monospace', fontSize: 13, color: scheme.onSurface),
            ),
          ),
          IconButton(
            tooltip: tr('help.copy'),
            icon: const Icon(Icons.copy_rounded, size: 18),
            onPressed: () async {
              await Clipboard.setData(ClipboardData(text: command));
              if (context.mounted) {
                ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(tr('help.copied'))));
              }
            },
          ),
        ],
      ),
    );
  }
}
