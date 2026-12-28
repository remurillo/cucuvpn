import 'package:flutter/foundation.dart' show LicenseEntry, LicenseEntryWithLineBreaks, LicenseRegistry;
import 'package:flutter/services.dart' show rootBundle;
import 'package:material_ui/material_ui.dart';

import '../i18n.dart';
import '../widgets.dart';
import 'help_screen.dart' show openExternal;

/// Añade al registro las licencias que no vienen de Flutter: la del Go con que se
/// compilan cucu-vpnd y cucu-vpn-exclude (solo usan su biblioteca estándar) y la
/// de wstunnel, que el paquete instala para la ofuscación.
void registerExtraLicenses() {
  LicenseRegistry.addLicense(() async* {
    final go = await rootBundle.loadString('assets/licencias/go.txt');
    yield LicenseEntryWithLineBreaks(const ['Go'], go);
    final wst = await rootBundle.loadString('assets/licencias/wstunnel.txt');
    yield LicenseEntryWithLineBreaks(const ['wstunnel'], wst);
  });
}

/// Licencias de código abierto y avisos sobre marcas y servicios de terceros.
class LegalScreen extends StatefulWidget {
  const LegalScreen({super.key});

  static Future<void> open(BuildContext context) =>
      Navigator.of(context).push<void>(MaterialPageRoute<void>(builder: (_) => const LegalScreen()));

  @override
  State<LegalScreen> createState() => _LegalScreenState();
}

class _LegalScreenState extends State<LegalScreen> {
  late final Future<Map<String, List<LicenseEntry>>> _licenses = _load();
  final _search = TextEditingController();
  String _query = '';

  static Future<Map<String, List<LicenseEntry>>> _load() async {
    final grouped = <String, List<LicenseEntry>>{};
    await for (final entry in LicenseRegistry.licenses) {
      for (final pkg in entry.packages) {
        grouped.putIfAbsent(pkg, () => []).add(entry);
      }
    }
    final keys = grouped.keys.toList()..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
    return {for (final k in keys) k: grouped[k]!};
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: CucuI18n.instance,
      builder: (context, _) => Scaffold(
        appBar: AppBar(title: Text(tr('legal.title'))),
        body: ListView(
          padding: const EdgeInsets.symmetric(vertical: 12),
          children: [
            CenteredContent(
              maxWidth: 760,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [_thirdParty(context), _openSource(context)],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _thirdParty(BuildContext context) {
    Widget item(IconData icon, String key) => ListTile(leading: Icon(icon), subtitle: Text(tr(key)));
    return SectionCard(
      title: tr('legal.third_title'),
      subtitle: tr('legal.third_subtitle'),
      children: [
        item(Icons.vpn_key_rounded, 'legal.wireguard'),
        item(Icons.cloud_rounded, 'legal.cloudflare'),
        Padding(
          padding: const EdgeInsets.only(left: 56, bottom: 4),
          child: Wrap(
            spacing: 8,
            children: [
              TextButton.icon(
                icon: const Icon(Icons.open_in_new_rounded, size: 16),
                label: Text(tr('legal.cloudflare_terms')),
                onPressed: () => openExternal('https://www.cloudflare.com/website-terms/'),
              ),
              TextButton.icon(
                icon: const Icon(Icons.open_in_new_rounded, size: 16),
                label: Text(tr('legal.cloudflare_privacy')),
                onPressed: () => openExternal('https://www.cloudflare.com/privacypolicy/'),
              ),
            ],
          ),
        ),
        item(Icons.dns_rounded, 'legal.quad9'),
        item(Icons.code_rounded, 'legal.go'),
      ],
    );
  }

  Widget _openSource(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final scheme = Theme.of(context).colorScheme;
    return SectionCard(
      title: tr('legal.oss_title'),
      subtitle: tr('legal.oss_subtitle'),
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
          child: TextField(
            controller: _search,
            onChanged: (v) => setState(() => _query = v.trim().toLowerCase()),
            decoration: InputDecoration(
              prefixIcon: const Icon(Icons.search_rounded),
              hintText: tr('legal.search'),
              border: const OutlineInputBorder(),
              isDense: true,
            ),
          ),
        ),
        FutureBuilder<Map<String, List<LicenseEntry>>>(
          future: _licenses,
          builder: (context, snap) {
            if (!snap.hasData) {
              return const Padding(padding: EdgeInsets.all(24), child: Center(child: CircularProgressIndicator()));
            }
            final names = snap.data!.keys.where((n) => n.toLowerCase().contains(_query)).toList();
            return Column(
              children: [
                for (final name in names)
                  ExpansionTile(
                    key: PageStorageKey('lic-$name'),
                    title: Text(name),
                    subtitle: Text(trCount('legal.entries', snap.data![name]!.length)),
                    shape: const Border(),
                    collapsedShape: const Border(),
                    childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                    expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      for (final entry in snap.data![name]!)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 16),
                          child: SelectableText(
                            entry.paragraphs.map((p) => '${'  ' * p.indent.clamp(0, 8)}${p.text}').join('\n\n'),
                            style: t.bodySmall?.copyWith(fontFamily: 'monospace', color: scheme.onSurfaceVariant),
                          ),
                        ),
                    ],
                  ),
              ],
            );
          },
        ),
      ],
    );
  }
}
