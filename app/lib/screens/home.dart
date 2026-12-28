import 'dart:io';
import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../daemon_client.dart';
import '../i18n.dart';
import '../split_words.dart';
import '../theme.dart';
import '../vpn_state.dart';
import '../widgets.dart';
import 'apps_screen.dart';
import 'update_ui.dart';
import 'settings_screen.dart';
import 'speed_screen.dart';
import 'help_screen.dart';
import 'tunnels_screen.dart';

const appVersion = String.fromEnvironment('APP_VERSION', defaultValue: '1.0.0');

/// Web de la marca, a la que lleva «Acerca de».
const cucuSoftwareUrl = 'https://cucusoftware.com/';

const colorOk = Color(0xFF22C55E);
const colorWarn = Color(0xFFF59E0B);

enum NavTab {
  home(Icons.shield_outlined, Icons.shield_rounded),
  tunnels(Icons.vpn_key_outlined, Icons.vpn_key_rounded),
  apps(Icons.call_split_outlined, Icons.call_split_rounded),
  speed(Icons.speed_outlined, Icons.speed_rounded),
  help(Icons.help_outline_rounded, Icons.help_rounded),
  settings(Icons.settings_outlined, Icons.settings_rounded);

  const NavTab(this.icon, this.selectedIcon);
  final IconData icon;
  final IconData selectedIcon;

  /// La pestaña de reparto cambia de nombre según el modo.
  String labelFor(AppState s) => this == NavTab.apps ? SplitWords.of(s).navLabel : tr('nav.$name');
}

/// Presentación del estado: color semántico, icono y textos.
class StatusLook {
  const StatusLook(this.color, this.icon, this.title, this.subtitle, this.pill);
  final Color color;
  final IconData icon;
  final String title;
  final String subtitle;
  final String pill;

  factory StatusLook.of(AppState s, ColorScheme scheme) {
    final st = s.status;
    switch (st.state) {
      case VpnState.connected:
        final hs = st.lastHandshake;
        final stale = hs == null || DateTime.now().difference(hs) > const Duration(minutes: 3);
        if (stale) {
          return StatusLook(colorWarn, Icons.hourglass_top_rounded, tr('status.waiting_title'),
              tr('status.waiting_subtitle'), tr('status.waiting_pill'));
        }
        return StatusLook(
            colorOk,
            Icons.verified_user_rounded,
            tr('status.connected_title'),
            trMode('status.connected_subtitle', st.options.includeMode, {'tunnel': st.tunnel}),
            tr('status.connected_pill'));
      case VpnState.blocked:
        return StatusLook(
            scheme.error,
            Icons.gpp_bad_rounded,
            tr('status.blocked_title'),
            tr('status.blocked_subtitle', {
              'reason': (st.error ?? tr('status.blocked_reason')).trim().replaceFirst(RegExp(r'\.$'), ''),
            }),
            tr('status.blocked_pill'));
      case VpnState.connecting:
        return StatusLook(cucuBlue, Icons.sync_rounded, tr('status.connecting_title'),
            tr('status.connecting_subtitle', {'tunnel': st.tunnel ?? ''}), tr('status.connecting_pill'));
      case VpnState.error:
        return StatusLook(scheme.error, Icons.error_outline_rounded, tr('status.error_title'),
            st.error ?? tr('status.error_subtitle'), tr('status.error_pill'));
      case VpnState.unavailable:
        return StatusLook(scheme.error, Icons.power_off_rounded, tr('status.unavailable_title'),
            tr('status.unavailable_subtitle'), tr('status.unavailable_pill'));
      case VpnState.disconnected:
        return StatusLook(colorWarn, Icons.shield_outlined, tr('status.disconnected_title'),
            tr('status.disconnected_subtitle'), tr('status.disconnected_pill'));
    }
  }
}

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key, required this.state});
  final AppState state;

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  // CUCU_TAB permite abrir otra pestaña al hacer capturas.
  NavTab _tab = NavTab.values.firstWhere(
    (t) => t.name == Platform.environment['CUCU_TAB'],
    orElse: () => NavTab.home,
  );
  AppState get s => widget.state;
  String? _shownError;

  @override
  void initState() {
    super.initState();
    s.addListener(_onState);
  }

  @override
  void dispose() {
    s.removeListener(_onState);
    super.dispose();
  }

  void _onState() {
    final e = s.lastError;
    if (e != null && e != _shownError && mounted) {
      _shownError = e;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(e), duration: const Duration(seconds: 6)));
    } else if (e == null) {
      _shownError = null;
    }
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: s,
      builder: (context, _) {
        final wide = MediaQuery.sizeOf(context).width >= 760;
        return wide ? _wide(context) : _narrow(context);
      },
    );
  }

  Widget _body({required bool isWide}) {
    switch (_tab) {
      case NavTab.home:
        return _Dashboard(state: s, isWide: isWide, goTo: (t) => setState(() => _tab = t));
      case NavTab.tunnels:
        return TunnelsScreen(state: s);
      case NavTab.apps:
        return AppsScreen(state: s);
      case NavTab.speed:
        return SpeedScreen(state: s);
      case NavTab.help:
        return const HelpScreen();
      case NavTab.settings:
        return SettingsScreen(state: s);
    }
  }

  Widget _wide(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Scaffold(
      body: Row(
        children: [
          Container(
            width: 228,
            decoration: BoxDecoration(
              color: scheme.surfaceContainerLow,
              border: Border(right: BorderSide(color: scheme.outlineVariant.withValues(alpha: 0.45))),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const _BrandHeader(),
                const SizedBox(height: 8),
                for (final item in NavTab.values) _navItem(context, item),
                const Spacer(),
                _SidebarCard(state: s),
              ],
            ),
          ),
          Expanded(
            child: Column(
              children: [
                _TopStatusBar(state: s, title: _tab.labelFor(s)),
                const UpdateBanner(),
                Expanded(child: _body(isWide: true)),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _navItem(BuildContext context, NavTab item) {
    final scheme = Theme.of(context).colorScheme;
    final sel = _tab == item;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 2),
      child: Material(
        color: sel ? scheme.primaryContainer : Colors.transparent,
        borderRadius: BorderRadius.circular(14),
        child: InkWell(
          borderRadius: BorderRadius.circular(14),
          onTap: () => setState(() => _tab = item),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
            child: Row(
              children: [
                Icon(sel ? item.selectedIcon : item.icon, size: 20, color: sel ? scheme.onPrimaryContainer : scheme.onSurfaceVariant),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    item.labelFor(s),
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: sel ? scheme.onPrimaryContainer : scheme.onSurface,
                      fontWeight: sel ? FontWeight.w700 : FontWeight.w500,
                      fontSize: 14,
                    ),
                  ),
                ),
                if (item == NavTab.apps && s.excludedApps.length + s.activeTargets.length > 0)
                  Badge(label: Text('${s.excludedApps.length + s.activeTargets.length}')),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _narrow(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Scaffold(
      body: Column(
        children: [
          Container(
            color: scheme.surfaceContainerLow,
            child: SafeArea(bottom: false, child: _TopStatusBar(state: s, title: _tab.labelFor(s))),
          ),
          const UpdateBanner(),
          Expanded(child: _body(isWide: false)),
        ],
      ),
      bottomNavigationBar: NavigationBar(
        selectedIndex: _tab.index,
        onDestinationSelected: (i) => setState(() => _tab = NavTab.values[i]),
        destinations: [
          for (final item in NavTab.values)
            NavigationDestination(icon: Icon(item.icon), selectedIcon: Icon(item.selectedIcon), label: item.labelFor(s)),
        ],
      ),
    );
  }
}

class _BrandHeader extends StatelessWidget {
  const _BrandHeader();

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final t = Theme.of(context).textTheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 18, 16, 10),
      child: Row(
        children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(10),
            child: Image.asset('assets/icon.png', width: 38, height: 38, fit: BoxFit.cover),
          ),
          const SizedBox(width: 11),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('CucuVPN', style: t.titleMedium?.copyWith(fontWeight: FontWeight.w700, color: scheme.onSurface)),
                Text('WireGuard', style: t.labelSmall?.copyWith(color: scheme.onSurfaceVariant)),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// Tarjeta inferior de la barra lateral: tráfico de la sesión.
class _SidebarCard extends StatelessWidget {
  const _SidebarCard({required this.state});
  final AppState state;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final t = Theme.of(context).textTheme;
    final st = state.status;
    final connected = st.state == VpnState.connected;
    return Padding(
      padding: const EdgeInsets.all(12),
      child: Container(
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: scheme.surfaceContainerHigh,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: scheme.outlineVariant.withValues(alpha: 0.45)),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Icon(Icons.swap_vert_rounded, size: 16, color: cucuBeak),
                const SizedBox(width: 6),
                Text(tr('sidebar.traffic'),
                    style: t.labelSmall?.copyWith(color: scheme.primary, fontWeight: FontWeight.w700, letterSpacing: 0.4)),
              ],
            ),
            const SizedBox(height: 8),
            if (connected) ...[
              Text('↓ ${formatBytes(st.rxBytes)}   ↑ ${formatBytes(st.txBytes)}',
                  style: t.bodyMedium?.copyWith(fontWeight: FontWeight.w700)),
              if (st.since != null)
                Text(tr('sidebar.connected_for', {'duration': formatDuration(DateTime.now().difference(st.since!))}),
                    style: t.labelSmall?.copyWith(color: scheme.onSurfaceVariant)),
            ] else
              Text(tr('sidebar.no_connection'), style: t.labelSmall?.copyWith(color: scheme.onSurfaceVariant)),
            const SizedBox(height: 6),
            Text(
              SplitWords.of(state).sidebar(state.excludedApps.length, state.activeTargets.length),
              style: t.labelSmall?.copyWith(color: scheme.onSurfaceVariant),
            ),
            if (st.options.killSwitch)
              Text(tr('sidebar.kill_switch'), style: t.labelSmall?.copyWith(color: scheme.onSurfaceVariant)),
          ],
        ),
      ),
    );
  }
}

class _TopStatusBar extends StatelessWidget {
  const _TopStatusBar({required this.state, required this.title});
  final AppState state;
  final String title;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final t = Theme.of(context).textTheme;
    final look = StatusLook.of(state, scheme);
    return Container(
      height: 60,
      padding: const EdgeInsets.symmetric(horizontal: 20),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerLow,
        border: Border(bottom: BorderSide(color: scheme.outlineVariant.withValues(alpha: 0.45))),
      ),
      child: Row(
        children: [
          Expanded(
            child: Text(title, overflow: TextOverflow.ellipsis, style: t.titleLarge?.copyWith(fontWeight: FontWeight.w700)),
          ),
          StatusPill(label: look.pill, icon: look.icon, color: look.color, tooltip: look.subtitle),
        ],
      ),
    );
  }
}

class _Dashboard extends StatefulWidget {
  const _Dashboard({required this.state, required this.isWide, required this.goTo});
  final AppState state;
  final bool isWide;
  final void Function(NavTab) goTo;

  @override
  State<_Dashboard> createState() => _DashboardState();
}

class _DashboardState extends State<_Dashboard> {
  Timer? _tick;

  @override
  void initState() {
    super.initState();
    // Refresca «hace X s» aunque el estado no cambie.
    _tick = Timer.periodic(const Duration(seconds: 1), (_) => mounted ? setState(() {}) : null);
  }

  @override
  void dispose() {
    _tick?.cancel();
    super.dispose();
  }

  AppState get s => widget.state;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final t = Theme.of(context).textTheme;
    final look = StatusLook.of(s, scheme);
    final st = s.status;
    final compact = MediaQuery.sizeOf(context).width < 600;

    if (s.tunnels.isEmpty) {
      return EmptyState(
        icon: Icons.vpn_key_off_outlined,
        title: tr('home.empty_title'),
        message: tr('home.empty_message'),
        action: FilledButton.icon(
          onPressed: () => widget.goTo(NavTab.tunnels),
          icon: const Icon(Icons.file_open_rounded, size: 18),
          label: Text(tr('home.import')),
        ),
      );
    }

    final connected = st.state == VpnState.connected;
    final blocked = st.state == VpnState.blocked;
    final canToggle = !s.busy && st.state != VpnState.unavailable && st.state != VpnState.connecting;
    final disconnectButton = FilledButton.tonalIcon(
      onPressed: canToggle ? s.disconnect : null,
      icon: const Icon(Icons.stop_circle_outlined, size: 18),
      label: Text(tr('common.disconnect')),
    );
    final Widget action = blocked
        ? Wrap(spacing: 8, runSpacing: 8, children: [
            FilledButton.icon(
              onPressed: canToggle && s.selectedTunnel != null ? s.connect : null,
              icon: const Icon(Icons.refresh_rounded, size: 18),
              label: Text(tr('common.retry')),
            ),
            disconnectButton,
          ])
        : connected || st.state == VpnState.error
        ? disconnectButton
        : FilledButton.icon(
            onPressed: canToggle && s.selectedTunnel != null ? s.connect : null,
            icon: s.busy
                ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                : const Icon(Icons.power_settings_new_rounded, size: 18),
            label: Text(tr('common.connect')),
          );

    final hero = Container(
      padding: const EdgeInsets.all(22),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHigh,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: look.color.withValues(alpha: 0.45)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                width: 56,
                height: 56,
                decoration: BoxDecoration(color: look.color.withValues(alpha: 0.14), shape: BoxShape.circle),
                child: Icon(look.icon, color: look.color, size: 30),
              ),
              const SizedBox(width: 16),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(look.title, style: t.headlineSmall?.copyWith(fontWeight: FontWeight.w700)),
                    const SizedBox(height: 4),
                    Text(look.subtitle, style: t.bodyMedium?.copyWith(color: scheme.onSurfaceVariant)),
                  ],
                ),
              ),
              if (!compact) ...[const SizedBox(width: 12), action],
            ],
          ),
          if (compact) ...[const SizedBox(height: 14), action],
          const SizedBox(height: 18),
          _TunnelPicker(state: s),
          if (st.state != VpnState.unavailable) ...[
            const SizedBox(height: 12),
            _ProtectionChips(options: st.options, onTap: () => widget.goTo(NavTab.settings)),
          ],
        ],
      ),
    );
    final w = SplitWords.of(s);

    return SingleChildScrollView(
      padding: EdgeInsets.symmetric(horizontal: widget.isWide ? 12 : 0, vertical: 20),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 880),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(padding: const EdgeInsets.symmetric(horizontal: 16), child: hero),
              const SizedBox(height: 16),
              if (connected) Padding(padding: const EdgeInsets.symmetric(horizontal: 16), child: _metrics(context)),
              if (st.warnings.isNotEmpty) ...[
                const SizedBox(height: 4),
                SectionCard(
                  title: tr('home.warnings'),
                  children: [
                    for (final w in st.warnings)
                      ListTile(
                        dense: true,
                        leading: const Icon(Icons.info_outline_rounded, color: colorWarn),
                        title: Text(w),
                      ),
                  ],
                ),
              ],
              const SizedBox(height: 4),
              SectionCard(
                title: w.dashTitle,
                subtitle: w.dashSubtitle,
                trailing: TextButton(onPressed: () => widget.goTo(NavTab.apps), child: Text(tr('home.manage'))),
                children: [
                  ListTile(
                    leading: const Icon(Icons.call_split_rounded),
                    title: Text(w.appsCount(s.excludedApps.length)),
                    subtitle: Text(st.excludedCount > 0
                        ? trMode('home.processes', w.include, {'count': st.excludedCount})
                        : tr('home.no_processes')),
                  ),
                  ListTile(
                    leading: const Icon(Icons.public_rounded),
                    title: Text(w.targetsCount(s.activeTargets.length)),
                    subtitle: Text(st.excludedDomains > 0
                        ? tr('home.domain_ips', {'count': st.domainIps})
                        : trMode('home.targets_hint', w.include)),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _metrics(BuildContext context) {
    final st = s.status;
    final hs = st.lastHandshake;
    final peer = st.peers.isNotEmpty ? st.peers.first : null;
    final tiles = [
      _Metric(icon: Icons.download_rounded, label: tr('home.received'), value: formatBytes(st.rxBytes)),
      _Metric(icon: Icons.upload_rounded, label: tr('home.sent'), value: formatBytes(st.txBytes)),
      _Metric(icon: Icons.handshake_outlined, label: tr('home.handshake'), value: hs == null ? tr('home.never') : formatAgo(hs)),
      st.obfuscation != null
          ? _Metric(icon: Icons.shield_moon_outlined, label: tr('home.server_obfuscated'), value: st.obfuscation!)
          : _Metric(icon: Icons.dns_outlined, label: tr('home.server'), value: peer?.endpoint.isNotEmpty == true ? peer!.endpoint : '—'),
      _Metric(icon: Icons.lan_outlined, label: tr('home.address'), value: st.addresses.isEmpty ? '—' : st.addresses.join(', ')),
      _Metric(icon: Icons.travel_explore_rounded, label: tr('home.dns'), value: st.dns.isEmpty ? tr('home.no_dns') : st.dns.join(', ')),
    ];
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: LayoutBuilder(builder: (context, c) {
        final cols = c.maxWidth >= 700 ? 3 : 2;
        final w = (c.maxWidth - (cols - 1) * 12) / cols;
        return Wrap(
          spacing: 12,
          runSpacing: 12,
          children: [for (final m in tiles) SizedBox(width: w, child: m)],
        );
      }),
    );
  }
}

class _Metric extends StatelessWidget {
  const _Metric({required this.icon, required this.label, required this.value});
  final IconData icon;
  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final t = Theme.of(context).textTheme;
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHigh,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: scheme.outlineVariant.withValues(alpha: 0.45)),
      ),
      child: Row(
        children: [
          Icon(icon, size: 20, color: scheme.primary),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(label, style: t.labelSmall?.copyWith(color: scheme.onSurfaceVariant)),
                Text(value, maxLines: 1, overflow: TextOverflow.ellipsis, style: t.bodyMedium?.copyWith(fontWeight: FontWeight.w600)),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _TunnelPicker extends StatelessWidget {
  const _TunnelPicker({required this.state});
  final AppState state;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final t = Theme.of(context).textTheme;
    final locked = state.status.state == VpnState.connected || state.busy;
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        Text(tr('home.tunnel'), style: t.labelLarge?.copyWith(color: scheme.onSurfaceVariant)),
        for (final tun in state.tunnels)
          ChoiceChip(
            label: Text(tun.name),
            selected: state.selectedTunnel == tun.name,
            shape: const StadiumBorder(),
            onSelected: locked ? null : (_) => state.selectTunnel(tun.name),
          ),
      ],
    );
  }
}

/// Resumen de las protecciones activas, bajo el selector de túnel.
class _ProtectionChips extends StatelessWidget {
  const _ProtectionChips({required this.options, required this.onTap});
  final VpnOptions options;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final muted = scheme.onSurfaceVariant;
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        StatusPill(
          label: options.killSwitch ? tr('home.ks_on') : tr('home.ks_off'),
          icon: options.killSwitch ? Icons.lock_rounded : Icons.lock_open_rounded,
          color: options.killSwitch ? colorOk : muted,
          tooltip: tr('home.ks_tip'),
          onTap: onTap,
        ),
        StatusPill(
          label: options.allowLan ? tr('home.lan_on') : tr('home.lan_off'),
          icon: options.allowLan ? Icons.lan_rounded : Icons.block_rounded,
          color: muted,
          tooltip: tr('home.lan_tip'),
          onTap: onTap,
        ),
        StatusPill(
          label: tr('home.leaks'),
          icon: Icons.verified_rounded,
          color: colorOk,
          tooltip: tr('home.leaks_tip'),
          onTap: onTap,
        ),
      ],
    );
  }
}
