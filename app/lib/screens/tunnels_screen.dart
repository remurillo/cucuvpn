import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';

import '../daemon_client.dart';
import '../i18n.dart';
import '../vpn_state.dart';
import '../widgets.dart';

class TunnelsScreen extends StatelessWidget {
  const TunnelsScreen({super.key, required this.state});
  final AppState state;

  Future<void> _import(BuildContext context) async {
    final res = await FilePicker.pickFiles(
      dialogTitle: tr('tunnels.import_dialog'),
      type: FileType.custom,
      allowedExtensions: ['conf'],
    );
    final path = res.isEmpty ? null : res.first.path;
    if (path == null || !context.mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    try {
      final warnings = await state.importTunnel(path);
      messenger.showSnackBar(SnackBar(
        content: Text(warnings.isEmpty
            ? tr('tunnels.imported')
            : tr('tunnels.imported_warnings', {'warnings': warnings.join(' · ')})),
        duration: const Duration(seconds: 6),
      ));
    } catch (e) {
      messenger.showSnackBar(SnackBar(content: Text(tr('tunnels.import_failed', {'error': e})), duration: const Duration(seconds: 8)));
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    if (state.tunnels.isEmpty) {
      return EmptyState(
        icon: Icons.vpn_key_off_outlined,
        title: tr('tunnels.empty_title'),
        message: tr('tunnels.empty_message'),
        action: FilledButton.icon(
          onPressed: () => _import(context),
          icon: const Icon(Icons.file_open_rounded, size: 18),
          label: Text(tr('tunnels.import_btn')),
        ),
      );
    }
    return ListView(
      padding: const EdgeInsets.symmetric(vertical: 12),
      children: [
        CenteredContent(
          child: SectionCard(
            title: tr('tunnels.title'),
            subtitle: tr('tunnels.subtitle'),
            trailing: FilledButton.tonalIcon(
              onPressed: () => _import(context),
              icon: const Icon(Icons.add_rounded, size: 18),
              label: Text(tr('tunnels.import_btn')),
            ),
            children: [
              for (final t in state.tunnels)
                Builder(builder: (context) {
                  final active = state.status.state == VpnState.connected && state.status.tunnel == t.name;
                  final sum = state.tunnelSummary(t);
                  final obfs = state.tunnelObfuscation(t);
                  return ListTile(
                    leading: CircleAvatar(
                      backgroundColor: scheme.primaryContainer,
                      foregroundColor: scheme.onPrimaryContainer,
                      child: const Icon(Icons.vpn_key_rounded, size: 20),
                    ),
                    title: Row(
                      children: [
                        Flexible(child: Text(t.name, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w600))),
                        if (active) ...[
                          const SizedBox(width: 8),
                          StatusPill(label: tr('tunnels.in_use'), icon: Icons.check_circle_rounded, color: Color(0xFF22C55E)),
                        ] else if (state.selectedTunnel == t.name) ...[
                          const SizedBox(width: 8),
                          StatusPill(label: tr('tunnels.chosen')),
                        ],
                        if (obfs != null) ...[
                          const SizedBox(width: 8),
                          StatusPill(label: tr('tunnels.obfs_pill'), icon: Icons.shield_moon_outlined, tooltip: tr('tunnels.obfs_pill_tip')),
                        ],
                      ],
                    ),
                    subtitle: Text(
                      [sum['endpoint'], sum['address']].whereType<String>().join(' · '),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    onTap: () => _details(context, t),
                    trailing: PopupMenuButton<String>(
                      tooltip: tr('tunnels.options'),
                      onSelected: (v) async {
                        if (v == 'use') state.selectTunnel(t.name);
                        if (v == 'rename') await _rename(context, t);
                        if (v == 'obfs' && context.mounted) await _obfuscation(context, t);
                        if (v == 'delete' && context.mounted) await _delete(context, t);
                      },
                      itemBuilder: (_) => [
                        PopupMenuItem(value: 'use', child: Text(tr('tunnels.use'))),
                        PopupMenuItem(value: 'rename', child: Text(tr('tunnels.rename'))),
                        PopupMenuItem(value: 'obfs', child: Text(tr('tunnels.obfs_menu'))),
                        PopupMenuItem(value: 'delete', child: Text(tr('common.delete'))),
                      ],
                    ),
                  );
                }),
            ],
          ),
        ),
      ],
    );
  }

  void _details(BuildContext context, TunnelFile t) {
    final sum = state.tunnelSummary(t);
    final obfs = state.tunnelObfuscation(t);
    if (obfs != null) sum['obfuscation'] = tr('tunnels.obfs_value', {'server': AppState.obfuscationServer(obfs)});
    final labels = {
      for (final k in ['address', 'dns', 'mtu', 'endpoint', 'obfuscation', 'allowedips']) k: tr('tunnels.field_$k'),
    };
    showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: Text(t.name),
        content: SizedBox(
          width: 440,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              for (final e in labels.entries)
                if (sum[e.key] != null)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 10),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(e.value, style: Theme.of(context).textTheme.labelSmall?.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant)),
                        SelectableText(sum[e.key]!),
                      ],
                    ),
                  ),
              if (sum['dns'] == null)
                Text(tr('tunnels.no_dns')),
            ],
          ),
        ),
        actions: [TextButton(onPressed: () => Navigator.pop(context), child: Text(tr('common.close')))],
      ),
    );
  }

  /// Ofuscación por HTTPS: la URL wss://servidor/clave que da el script del servidor.
  Future<void> _obfuscation(BuildContext context, TunnelFile t) async {
    final current = state.tunnelObfuscation(t);
    final ctrl = TextEditingController(text: current ?? '');
    final messenger = ScaffoldMessenger.of(context);
    String? error;
    await showDialog<bool>(
      context: context,
      builder: (context) => StatefulBuilder(builder: (context, setLocal) {
        Future<void> save(String? url) async {
          try {
            final reconnect = await state.setTunnelObfuscation(t, url);
            if (!context.mounted) return;
            Navigator.pop(context, true);
            final key = (url == null || url.trim().isEmpty) ? 'tunnels.obfs_removed' : 'tunnels.obfs_saved';
            messenger.showSnackBar(SnackBar(
              content: Text(reconnect ? '${tr(key)} ${tr('tunnels.obfs_reconnect')}' : tr(key)),
              duration: const Duration(seconds: 6),
            ));
          } catch (e) {
            setLocal(() => error = '$e'.replaceFirst('Exception: ', ''));
          }
        }

        return AlertDialog(
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
          title: Text(tr('tunnels.obfs_title')),
          content: SizedBox(
            width: 480,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(tr('tunnels.obfs_explain')),
                const SizedBox(height: 16),
                TextField(
                  controller: ctrl,
                  autofocus: true,
                  decoration: InputDecoration(
                    labelText: tr('tunnels.obfs_url'),
                    hintText: 'wss://203.0.113.5/clave-secreta',
                    errorText: error,
                    errorMaxLines: 3,
                  ),
                  onSubmitted: (v) => save(v),
                ),
                const SizedBox(height: 8),
                Text(tr('tunnels.obfs_where'), style: Theme.of(context).textTheme.bodySmall),
              ],
            ),
          ),
          actions: [
            if (current != null) TextButton(onPressed: () => save(null), child: Text(tr('tunnels.obfs_remove'))),
            TextButton(onPressed: () => Navigator.pop(context, false), child: Text(tr('common.cancel'))),
            FilledButton(onPressed: () => save(ctrl.text), child: Text(tr('common.save'))),
          ],
        );
      }),
    );
    ctrl.dispose();
  }

  Future<void> _rename(BuildContext context, TunnelFile t) async {
    final ctrl = TextEditingController(text: t.name);
    final name = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(tr('tunnels.rename_title')),
        content: TextField(controller: ctrl, autofocus: true, onSubmitted: (v) => Navigator.pop(context, v)),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: Text(tr('common.cancel'))),
          FilledButton(onPressed: () => Navigator.pop(context, ctrl.text), child: Text(tr('common.save'))),
        ],
      ),
    );
    if (name == null || name.trim().isEmpty || name == t.name) return;
    try {
      await state.renameTunnel(t, name);
    } catch (e) {
      if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$e'.replaceFirst('Exception: ', ''))));
    }
  }

  Future<void> _delete(BuildContext context, TunnelFile t) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(tr('tunnels.delete_title', {'name': t.name})),
        content: Text(tr('tunnels.delete_message')),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: Text(tr('common.cancel'))),
          FilledButton(onPressed: () => Navigator.pop(context, true), child: Text(tr('common.delete'))),
        ],
      ),
    );
    if (ok == true) await state.deleteTunnel(t);
  }
}
