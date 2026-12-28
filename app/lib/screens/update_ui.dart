import 'package:material_ui/material_ui.dart';

import '../i18n.dart';
import '../update.dart';
import '../widgets.dart';
import 'home.dart' show appVersion;

String _mb(int bytes) => '${(bytes / (1 << 20)).toStringAsFixed(1)} MB';

String _hora(DateTime d) => '${d.hour.toString().padLeft(2, '0')}:${d.minute.toString().padLeft(2, '0')}';

String _sinException(Object e) => '$e'.replaceFirst('Exception: ', '');

Future<void> _install(BuildContext context, Updater u) async {
  try {
    await u.install();
  } catch (e) {
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('${tr('update.title')}: ${_sinException(e)}'), duration: const Duration(seconds: 6)),
      );
    }
  }
}

/// Aviso de versión nueva, encima del contenido de cada pantalla.
class UpdateBanner extends StatelessWidget {
  const UpdateBanner({super.key});

  @override
  Widget build(BuildContext context) {
    final u = appUpdater;
    if (u == null) return const SizedBox.shrink();
    return ListenableBuilder(
      listenable: Listenable.merge([u, CucuI18n.instance]),
      builder: (context, _) {
        final info = u.available;
        if (info == null) return const SizedBox.shrink();
        final scheme = Theme.of(context).colorScheme;
        final detalle = u.progress != null
            ? tr('update.downloading', {'percent': '${(u.progress! * 100).floor()}'})
            : (info.notes.isEmpty ? _mb(info.size) : info.notes);
        return Container(
          margin: const EdgeInsets.fromLTRB(16, 12, 16, 0),
          padding: const EdgeInsets.fromLTRB(16, 12, 14, 12),
          decoration: BoxDecoration(
            color: scheme.primaryContainer,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: scheme.primary.withValues(alpha: 0.35)),
          ),
          child: Row(
            children: [
              Icon(Icons.system_update_rounded, color: scheme.onPrimaryContainer),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      tr('update.available', {'version': info.version}),
                      style: TextStyle(fontWeight: FontWeight.w700, color: scheme.onPrimaryContainer),
                    ),
                    Text(detalle, maxLines: 2, overflow: TextOverflow.ellipsis, style: TextStyle(color: scheme.onPrimaryContainer)),
                  ],
                ),
              ),
              const SizedBox(width: 10),
              u.installing
                  ? const SizedBox(width: 24, height: 24, child: CircularProgressIndicator(strokeWidth: 2.5))
                  : FilledButton(onPressed: () => _install(context, u), child: Text(tr('update.install'))),
            ],
          ),
        );
      },
    );
  }
}

/// Sección de Ajustes: buscar versiones solo o no, y buscar ahora.
class UpdateSettingsCard extends StatefulWidget {
  const UpdateSettingsCard({super.key});

  @override
  State<UpdateSettingsCard> createState() => _UpdateSettingsCardState();
}

class _UpdateSettingsCardState extends State<UpdateSettingsCard> {
  bool _checking = false;

  Future<void> _checkNow(Updater u) async {
    setState(() => _checking = true);
    try {
      final r = await u.check();
      if (mounted && r == null) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(tr('update.up_to_date', {'version': appVersion}))));
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('${tr('update.check_failed')}: ${_sinException(e)}')));
      }
    } finally {
      if (mounted) setState(() => _checking = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final u = appUpdater;
    if (u == null) return const SizedBox.shrink();
    return ListenableBuilder(
      listenable: Listenable.merge([u, CucuI18n.instance]),
      builder: (context, _) {
        final String estado;
        if (!u.supported) {
          estado = tr('update.not_supported');
        } else if (u.available != null) {
          estado = tr('update.available', {'version': u.available!.version});
        } else if (u.lastError != null && u.lastCheck != null) {
          estado = tr('update.last_failed', {'time': _hora(u.lastCheck!)});
        } else if (u.lastCheck != null) {
          estado = tr('update.last_ok', {'time': _hora(u.lastCheck!)});
        } else {
          estado = tr('update.have_version', {'version': appVersion});
        }
        return SectionCard(
          title: tr('update.section'),
          subtitle: tr('update.section_subtitle'),
          children: [
            SwitchListTile(
              secondary: const Icon(Icons.system_update_rounded),
              title: Text(tr('update.auto')),
              subtitle: Text(tr('update.auto_subtitle')),
              value: u.supported && u.enabled,
              onChanged: u.supported ? u.setEnabled : null,
            ),
            ListTile(
              leading: const Icon(Icons.update_rounded),
              title: Text(tr('update.have_version', {'version': appVersion})),
              subtitle: Text(estado),
              trailing: _checking
                  ? const SizedBox(width: 24, height: 24, child: CircularProgressIndicator(strokeWidth: 2.5))
                  : u.available != null && !u.installing
                      ? FilledButton(onPressed: () => _install(context, u), child: Text(tr('update.install')))
                      : OutlinedButton(
                          onPressed: u.supported && !u.installing ? () => _checkNow(u) : null,
                          child: Text(tr('update.check_now')),
                        ),
            ),
          ],
        );
      },
    );
  }
}
