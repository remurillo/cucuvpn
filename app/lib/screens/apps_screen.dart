import 'dart:io';

import 'package:material_ui/material_ui.dart';

import '../daemon_client.dart';
import '../desktop_apps.dart';
import '../i18n.dart';
import '../split_words.dart';
import '../targets.dart';
import '../vpn_state.dart';
import '../widgets.dart';

/// Reparto del tráfico: apps y direcciones que salen fuera de la VPN (modo
/// «excluir») o las únicas que van por ella (modo «incluir»).
class AppsScreen extends StatefulWidget {
  const AppsScreen({super.key, required this.state});
  final AppState state;

  @override
  State<AppsScreen> createState() => _AppsScreenState();
}

class _AppsScreenState extends State<AppsScreen> {
  final _search = TextEditingController();
  bool _onlyExcluded = false;
  String _section = Platform.environment['CUCU_SECCION'] ?? 'apps';

  AppState get s => widget.state;

  @override
  void initState() {
    super.initState();
    s.loadApps();
    _search.addListener(() => setState(() {}));
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  Future<void> _toggle(DesktopApp a, bool exclude) async {
    final messenger = ScaffoldMessenger.of(context);
    try {
      final w = SplitWords.of(s);
      final moved = await s.setExcluded(a, exclude);
      final base = exclude ? w.willOpen(a.name) : w.back(a.name);
      final extra = moved > 0
          ? (exclude ? tr('apps.applied_processes', {'count': moved}) : tr('apps.applied'))
          : (exclude ? tr('apps.reopen_hint') : '');
      messenger.showSnackBar(SnackBar(
        content: Text(extra.isEmpty ? base : '$base. $extra'),
        duration: const Duration(seconds: 6),
      ));
    } catch (e) {
      messenger.showSnackBar(SnackBar(content: Text(tr('apps.change_failed', {'error': e}))));
    }
  }

  Future<void> _applyNow(DesktopApp a) async {
    final messenger = ScaffoldMessenger.of(context);
    try {
      final w = SplitWords.of(s);
      final moved = await s.applyToRunning(a);
      messenger.showSnackBar(SnackBar(
        duration: const Duration(seconds: 6),
        content: Text(moved > 0
            ? trMode('apps.moved', w.include, {'name': a.name, 'count': moved})
            : trMode('apps.not_open', w.include, {'name': a.name})),
      ));
    } catch (e) {
      messenger.showSnackBar(SnackBar(content: Text(tr('apps.apply_failed', {'error': e}))));
    }
  }

  Future<void> _setMode(String mode) async {
    if (mode == s.options.mode) return;
    final include = mode == 'include';
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(trMode('apps.mode_dialog_title', include)),
        content: Text(trMode('apps.mode_dialog_body', include)),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: Text(tr('common.cancel'))),
          FilledButton(onPressed: () => Navigator.pop(context, true), child: Text(tr('common.change'))),
        ],
      ),
    );
    if (ok == true) await s.setOptions(mode: mode);
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: s,
      builder: (context, _) {
        final scheme = Theme.of(context).colorScheme;
        final w = SplitWords.of(s);
        final available = s.status.state != VpnState.unavailable;
        final modeCard = SectionCard(
          title: tr('apps.mode'),
          padding: const EdgeInsets.all(12),
          children: [
            SegmentedButton<String>(
              segments: [
                ButtonSegment(
                  value: 'exclude',
                  icon: const Icon(Icons.shield_rounded),
                  label: Text(tr('apps.mode_exclude')),
                ),
                ButtonSegment(
                  value: 'include',
                  icon: const Icon(Icons.vpn_lock_rounded),
                  label: Text(tr('apps.mode_include')),
                ),
              ],
              selected: {s.options.mode},
              showSelectedIcon: false,
              onSelectionChanged: available ? (v) => _setMode(v.first) : null,
            ),
          ],
        );
        final selector = Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 10),
          child: SegmentedButton<String>(
            segments: [
              ButtonSegment(
                value: 'apps',
                icon: const Icon(Icons.apps_rounded),
                label: Text(tr('apps.section_apps', {'count': s.excludedApps.length})),
              ),
              ButtonSegment(
                value: 'targets',
                icon: const Icon(Icons.public_rounded),
                label: Text(tr('apps.section_targets', {'count': s.excludedTargets.length})),
              ),
            ],
            selected: {_section},
            showSelectedIcon: false,
            onSelectionChanged: (v) => setState(() => _section = v.first),
          ),
        );
        if (_section == 'targets') {
          return ListView(
            padding: const EdgeInsets.symmetric(vertical: 12),
            children: [
              CenteredContent(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [modeCard, selector, _TargetsSection(state: s)],
                ),
              ),
            ],
          );
        }
        final apps = s.apps;
        if (apps == null) {
          return const Center(child: CircularProgressIndicator());
        }
        final q = _search.text.trim().toLowerCase();
        final list = apps.where((a) {
          if (_onlyExcluded && !s.isExcluded(a)) return false;
          return q.isEmpty || a.name.toLowerCase().contains(q) || a.id.toLowerCase().contains(q);
        }).toList()
          ..sort((a, b) {
            final ea = s.isExcluded(a), eb = s.isExcluded(b);
            if (ea != eb) return ea ? -1 : 1;
            return a.name.toLowerCase().compareTo(b.name.toLowerCase());
          });

        return ListView(
          padding: const EdgeInsets.symmetric(vertical: 12),
          children: [
            CenteredContent(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  modeCard,
                  selector,
                  _InfoBox(text: w.appsInfo),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
                    child: Row(
                      children: [
                        Expanded(
                          child: TextField(
                            controller: _search,
                            decoration: InputDecoration(
                              hintText: tr('apps.search'),
                              prefixIcon: const Icon(Icons.search_rounded),
                              filled: true,
                              fillColor: scheme.surfaceContainerHigh,
                              isDense: true,
                              border: OutlineInputBorder(
                                borderRadius: BorderRadius.circular(15),
                                borderSide: BorderSide(color: scheme.outlineVariant.withValues(alpha: 0.45)),
                              ),
                              enabledBorder: OutlineInputBorder(
                                borderRadius: BorderRadius.circular(15),
                                borderSide: BorderSide(color: scheme.outlineVariant.withValues(alpha: 0.45)),
                              ),
                              focusedBorder: OutlineInputBorder(
                                borderRadius: BorderRadius.circular(15),
                                borderSide: BorderSide(color: scheme.primary, width: 1.4),
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        FilterChip(
                          label: Text('${w.filter} (${s.excludedApps.length})'),
                          selected: _onlyExcluded,
                          shape: const StadiumBorder(),
                          onSelected: (v) => setState(() => _onlyExcluded = v),
                        ),
                        IconButton(
                          tooltip: tr('apps.rescan'),
                          onPressed: s.loadingApps ? null : () => s.loadApps(force: true),
                          icon: const Icon(Icons.refresh_rounded),
                        ),
                      ],
                    ),
                  ),
                  if (list.isEmpty)
                    EmptyState(
                      icon: Icons.apps_outage_rounded,
                      title: _onlyExcluded ? w.noApps : tr('apps.no_results'),
                      message: _onlyExcluded ? w.noAppsMessage : tr('apps.no_results_message'),
                    )
                  else
                    SectionCard(
                      children: [for (final a in list) _AppRow(app: a, state: s, onToggle: _toggle, onApplyNow: _applyNow)],
                    ),
                ],
              ),
            ),
          ],
        );
      },
    );
  }
}

class _AppRow extends StatelessWidget {
  const _AppRow({required this.app, required this.state, required this.onToggle, required this.onApplyNow});
  final DesktopApp app;
  final AppState state;
  final Future<void> Function(DesktopApp, bool) onToggle;
  final Future<void> Function(DesktopApp) onApplyNow;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final excluded = state.isExcluded(app);
    final w = SplitWords.of(state);
    final kind = app.flatpak ? 'Flatpak' : (app.snap ? 'Snap' : null);
    return ListTile(
      leading: _AppIcon(app: app),
      title: Text(app.name,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(fontWeight: excluded ? FontWeight.w700 : FontWeight.w500)),
      subtitle: Text(
        [?kind, if (app.comment.isNotEmpty) app.comment].join(' · '),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(color: scheme.onSurfaceVariant),
      ),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (excluded) ...[
            IconButton(
              tooltip: tr('apps.apply_now_tip'),
              icon: const Icon(Icons.bolt_rounded),
              onPressed: () => onApplyNow(app),
            ),
            IconButton(
              tooltip: w.openNowTip,
              icon: const Icon(Icons.open_in_new_rounded),
              onPressed: () => state.launchWithoutVpn(app),
            ),
            StatusPill(label: w.pill, icon: w.pillIcon, color: w.pillColor),
            const SizedBox(width: 8),
          ],
          Tooltip(
            message: excluded ? w.unmarkTip : w.markTip,
            child: Switch(value: excluded, onChanged: (v) => onToggle(app, v)),
          ),
        ],
      ),
    );
  }
}

class _AppIcon extends StatelessWidget {
  const _AppIcon({required this.app});
  final DesktopApp app;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final path = app.iconPath;
    final letter = Container(
      width: 40,
      height: 40,
      alignment: Alignment.center,
      decoration: BoxDecoration(color: scheme.primaryContainer, borderRadius: BorderRadius.circular(10)),
      child: Text(app.name.characters.first.toUpperCase(),
          style: TextStyle(color: scheme.onPrimaryContainer, fontWeight: FontWeight.w700)),
    );
    if (path == null) return letter;
    return SizedBox(
      width: 40,
      height: 40,
      child: Image.file(File(path), width: 40, height: 40, errorBuilder: (_, _, _) => letter, cacheWidth: 80),
    );
  }
}


/// Aviso informativo con el estilo de la pantalla.
class _InfoBox extends StatelessWidget {
  const _InfoBox({required this.text});
  final String text;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
      child: Container(
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: scheme.primary.withValues(alpha: 0.08),
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: scheme.primary.withValues(alpha: 0.25)),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(Icons.info_outline_rounded, color: scheme.primary, size: 20),
            const SizedBox(width: 10),
            Expanded(child: Text(text, style: Theme.of(context).textTheme.bodySmall)),
          ],
        ),
      ),
    );
  }
}

/// IPs, redes y dominios fuera de la VPN.
class _TargetsSection extends StatefulWidget {
  const _TargetsSection({required this.state});
  final AppState state;

  @override
  State<_TargetsSection> createState() => _TargetsSectionState();
}

class _TargetsSectionState extends State<_TargetsSection> {
  final _input = TextEditingController();
  String? _error;
  bool _adding = false;

  @override
  void dispose() {
    _input.dispose();
    super.dispose();
  }

  Future<void> _add() async {
    final raw = _input.text;
    if (raw.trim().isEmpty || _adding) return;
    setState(() {
      _adding = true;
      _error = null;
    });
    final messenger = ScaffoldMessenger.of(context);
    final w = SplitWords.of(widget.state);
    try {
      final t = await widget.state.addTarget(raw);
      _input.clear();
      messenger.showSnackBar(SnackBar(
        content: Text(trMode(t.kind == 'domain' ? 'targets.added_domain' : 'targets.added', w.include, {'value': t.value})),
      ));
    } catch (e) {
      setState(() => _error = '$e'.replaceFirst('Exception: ', ''));
    } finally {
      if (mounted) setState(() => _adding = false);
    }
  }

  Future<void> _togglePause(String value, bool paused) async {
    final messenger = ScaffoldMessenger.of(context);
    final w = SplitWords.of(widget.state);
    await widget.state.setTargetPaused(value, paused);
    if (!mounted) return;
    messenger.hideCurrentSnackBar();
    messenger.showSnackBar(SnackBar(
      content: Text(paused
          ? trMode('targets.paused_toast', w.include, {'value': value})
          : trMode('targets.resumed_toast', w.include, {'value': value})),
    ));
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.state;
    final scheme = Theme.of(context).colorScheme;
    final st = s.status;
    final w = SplitWords.of(s);
    final preview = ExcludedTarget.parse(_input.text);
    final border = OutlineInputBorder(
      borderRadius: BorderRadius.circular(15),
      borderSide: BorderSide(color: scheme.outlineVariant.withValues(alpha: 0.45)),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _InfoBox(text: w.targetsInfo),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: TextField(
                  controller: _input,
                  onChanged: (_) => setState(() => _error = null),
                  onSubmitted: (_) => _add(),
                  decoration: InputDecoration(
                    hintText: tr('targets.hint'),
                    prefixIcon: const Icon(Icons.add_link_rounded),
                    filled: true,
                    fillColor: scheme.surfaceContainerHigh,
                    isDense: true,
                    border: border,
                    enabledBorder: border,
                    focusedBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(15),
                      borderSide: BorderSide(color: scheme.primary, width: 1.4),
                    ),
                    errorText: _error,
                    helperText: _input.text.trim().isEmpty
                        ? null
                        : (preview == null
                            ? tr('targets.not_valid')
                            : tr('targets.will_add', {'value': preview.value, 'kind': preview.label})),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              FilledButton.icon(
                onPressed: preview == null || _adding ? null : _add,
                icon: const Icon(Icons.add_rounded, size: 18),
                label: Text(tr('common.add')),
              ),
            ],
          ),
        ),
        if (s.excludedTargets.isEmpty)
          EmptyState(
            icon: Icons.public_off_rounded,
            title: w.noTargets,
            message: w.noTargetsMessage,
          )
        else
          SectionCard(
            title: w.targetsTitle,
            subtitle: st.state == VpnState.connected && st.excludedDomains > 0
                ? tr('home.domain_ips', {'count': st.domainIps})
                : null,
            children: [
              for (final v in s.excludedTargets)
                Builder(builder: (context) {
                  final t = ExcludedTarget.parse(v);
                  final paused = s.isTargetPaused(v);
                  final icon = switch (t?.kind) {
                    'domain' => Icons.language_rounded,
                    'net' => Icons.lan_rounded,
                    _ => Icons.dns_rounded,
                  };
                  final kindLabel = t?.label ?? '';
                  final subtitle = paused
                      ? [if (kindLabel.isNotEmpty) kindLabel, trMode('targets.paused_hint', w.include)].join(' · ')
                      : kindLabel;
                  return ListTile(
                    leading: Icon(
                      icon,
                      color: paused ? scheme.onSurfaceVariant.withValues(alpha: 0.55) : scheme.primary,
                    ),
                    title: Text(
                      v,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontWeight: paused ? FontWeight.w500 : FontWeight.w600,
                        color: paused ? scheme.onSurfaceVariant : null,
                      ),
                    ),
                    subtitle: Text(
                      subtitle,
                      style: paused ? TextStyle(color: scheme.onSurfaceVariant) : null,
                    ),
                    trailing: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (paused) ...[
                          StatusPill(
                            label: tr('targets.paused_pill'),
                            icon: Icons.pause_rounded,
                            color: scheme.onSurfaceVariant,
                          ),
                          const SizedBox(width: 4),
                        ],
                        IconButton(
                          tooltip: paused
                              ? trMode('targets.resume', w.include)
                              : trMode('targets.pause', w.include),
                          icon: Icon(
                            paused ? Icons.play_circle_outline_rounded : Icons.pause_circle_outline_rounded,
                            color: paused ? scheme.primary : null,
                          ),
                          onPressed: () => _togglePause(v, !paused),
                        ),
                        IconButton(
                          tooltip: tr('targets.remove'),
                          icon: const Icon(Icons.delete_outline_rounded),
                          onPressed: () => s.removeTarget(v),
                        ),
                      ],
                    ),
                  );
                }),
            ],
          ),
      ],
    );
  }
}
