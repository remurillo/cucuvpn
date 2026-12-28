import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../daemon_client.dart';
import '../i18n.dart';
import '../vpn_state.dart';
import '../widgets.dart';
import 'legal_screen.dart';

/// Colores de las fases, como en los test de velocidad clásicos.
const speedDownColor = Color(0xFF22D3EE);
const speedUpColor = Color(0xFFA78BFA);

/// Marcas del velocímetro (Mbit/s): escala no lineal para que se lea bien
/// tanto una conexión lenta como una de fibra.
const _gaugeTicks = [0.0, 5, 10, 50, 100, 250, 500, 750, 1000];

/// Una fase dura 8 s y se pregunta el avance cada 250 ms.
const _samplesPerPhase = 32;

String formatMbps(double v) {
  final s = v >= 100 ? v.toStringAsFixed(0) : (v >= 10 ? v.toStringAsFixed(1) : v.toStringAsFixed(2));
  return s.replaceAll('.', tr('format.decimal'));
}

String formatDate(DateTime d) {
  String two(int n) => n.toString().padLeft(2, '0');
  return tr('format.date', {
    'd': two(d.day),
    'm': two(d.month),
    'y': d.year,
    'h': two(d.hour),
    'min': two(d.minute),
  });
}

/// Sección «Test de velocidad»: velocímetro en vivo, gráfica, comparación con
/// y sin VPN e historial.
class SpeedScreen extends StatefulWidget {
  const SpeedScreen({super.key, required this.state});
  final AppState state;

  @override
  State<SpeedScreen> createState() => _SpeedScreenState();
}

class _SpeedScreenState extends State<SpeedScreen> {
  AppState get s => widget.state;

  /// Camino que se enseña en las cifras de arriba cuando no se está midiendo.
  String? _shownPath;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: s,
      builder: (context, _) {
        final last = s.speedHistory.isEmpty ? null : s.speedHistory.first;
        final vpn = s.speedVpn ?? (s.speedRunning ? null : last?.vpn);
        final direct = s.speedDirect ?? (s.speedRunning ? null : last?.direct);
        return ListView(
          padding: const EdgeInsets.symmetric(vertical: 12),
          children: [
            CenteredContent(
              maxWidth: 760,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _hero(context, vpn, direct, last),
                  if (vpn != null && direct != null) _Comparison(vpn: vpn, direct: direct),
                  _History(state: s),
                ],
              ),
            ),
          ],
        );
      },
    );
  }

  Widget _hero(BuildContext context, SpeedResult? vpn, SpeedResult? direct, SpeedRecord? last) {
    final scheme = Theme.of(context).colorScheme;
    final t = Theme.of(context).textTheme;
    final live = s.speedLive;
    final available = s.status.state != VpnState.unavailable;
    final connected = s.status.state == VpnState.connected;

    // Camino de las cifras: el que se mide ahora o el elegido de la última medición.
    final String path;
    if (s.speedRunning) {
      path = live?.path.isNotEmpty == true ? live!.path : (s.speedVpn == null && connected ? 'vpn' : 'direct');
    } else {
      final options = [if (vpn != null) 'vpn', if (direct != null) 'direct'];
      path = options.contains(_shownPath) ? _shownPath! : (options.isEmpty ? 'vpn' : options.first);
    }
    final result = path == 'vpn' ? vpn : direct;
    final liveHere = s.speedRunning && live != null && live.path == path ? live : null;

    double? ping = result?.latencyMs;
    double? down = result?.downMbps;
    double? up = result?.upMbps;
    String active = '';
    if (liveHere != null) {
      active = liveHere.phase;
      ping = liveHere.latencyMs > 0 ? liveHere.latencyMs : null;
      down = liveHere.phase == 'upload' || liveHere.phase == 'done'
          ? liveHere.downMbps
          : (liveHere.phase == 'download' ? liveHere.mbps : null);
      up = liveHere.phase == 'upload' ? liveHere.mbps : (liveHere.phase == 'done' ? liveHere.upMbps : null);
    }

    final String subtitle;
    if (s.speedRunning) {
      subtitle = liveHere != null && liveHere.running
          ? tr('speed.phase_${liveHere.phase}_$path')
          : (s.speedPhase ?? '');
    } else if (s.speedError != null) {
      subtitle = s.speedError!;
    } else if (!available) {
      subtitle = tr('speed.unavailable');
    } else if (s.speedAt != null || last != null) {
      subtitle = tr('speed.measured', {'ago': formatAgo(s.speedAt ?? last!.at)});
    } else {
      subtitle = connected ? tr('speed.compare_hint') : tr('speed.vpn_off_hint');
    }

    final pathLabel = path == 'vpn'
        ? (s.status.tunnel != null && (connected || s.speedRunning)
            ? '${tr('speed.via_vpn')} · ${s.status.tunnel}'
            : tr('speed.via_vpn'))
        : tr('speed.direct');

    return Container(
      margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
      padding: const EdgeInsets.fromLTRB(20, 18, 20, 16),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHigh,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: scheme.outlineVariant.withValues(alpha: 0.45)),
      ),
      child: Column(
        children: [
          // Camino medido: selector al terminar, píldora mientras se mide.
          if (!s.speedRunning && vpn != null && direct != null)
            SegmentedButton<String>(
              segments: [
                ButtonSegment(value: 'vpn', icon: const Icon(Icons.vpn_lock_rounded), label: Text(tr('speed.via_vpn'))),
                ButtonSegment(value: 'direct', icon: const Icon(Icons.public_rounded), label: Text(tr('speed.direct'))),
              ],
              selected: {path},
              showSelectedIcon: false,
              onSelectionChanged: (v) => setState(() => _shownPath = v.first),
            )
          else
            StatusPill(
              label: pathLabel,
              icon: path == 'vpn' ? Icons.vpn_lock_rounded : Icons.public_rounded,
              color: path == 'vpn' ? const Color(0xFF22C55E) : scheme.onSurfaceVariant,
            ),
          const SizedBox(height: 16),
          Row(
            children: [
              Expanded(
                child: _Figure(
                  icon: Icons.timer_outlined,
                  label: tr('speed.ping'),
                  unit: 'ms',
                  value: ping?.toStringAsFixed(0),
                  color: scheme.onSurface,
                  active: active == 'latency',
                ),
              ),
              Expanded(
                child: _Figure(
                  icon: Icons.arrow_circle_down_rounded,
                  label: tr('speed.download'),
                  unit: 'Mbit/s',
                  value: down == null ? null : formatMbps(down),
                  color: speedDownColor,
                  active: active == 'download',
                ),
              ),
              Expanded(
                child: _Figure(
                  icon: Icons.arrow_circle_up_rounded,
                  label: tr('speed.upload'),
                  unit: 'Mbit/s',
                  value: up == null ? null : formatMbps(up),
                  color: speedUpColor,
                  active: active == 'upload',
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          SizedBox(
            height: 300,
            child: s.speedRunning
                ? _LiveGauge(live: liveHere ?? live)
                : _GoButton(enabled: available, onTap: s.runSpeedTest),
          ),
          if (s.speedRunning || (s.speedSamples['$path.download']?.isNotEmpty ?? false))
            _LiveChart(
              down: s.speedSamples['$path.download'] ?? const [],
              up: s.speedSamples['$path.upload'] ?? const [],
            ),
          const SizedBox(height: 10),
          Text(
            subtitle,
            textAlign: TextAlign.center,
            style: t.bodySmall?.copyWith(color: s.speedError != null && !s.speedRunning ? scheme.error : scheme.onSurfaceVariant),
          ),
          const SizedBox(height: 4),
          Text(
            tr('speed.subtitle'),
            textAlign: TextAlign.center,
            style: t.labelSmall?.copyWith(color: scheme.onSurfaceVariant.withValues(alpha: 0.75)),
          ),
          TextButton(
            style: TextButton.styleFrom(
              visualDensity: VisualDensity.compact,
              textStyle: t.labelSmall,
              foregroundColor: scheme.onSurfaceVariant.withValues(alpha: 0.75),
            ),
            onPressed: () => LegalScreen.open(context),
            child: Text(tr('speed.cloudflare_note'), textAlign: TextAlign.center),
          ),
        ],
      ),
    );
  }
}

/// Cifra de arriba: «LATENCIA 23 ms», «DESCARGA 312 Mbit/s»...
class _Figure extends StatelessWidget {
  const _Figure({
    required this.icon,
    required this.label,
    required this.unit,
    required this.value,
    required this.color,
    required this.active,
  });
  final IconData icon;
  final String label;
  final String unit;
  final String? value;
  final Color color;
  final bool active;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final t = Theme.of(context).textTheme;
    return AnimatedOpacity(
      duration: const Duration(milliseconds: 250),
      opacity: value == null && !active ? 0.55 : 1,
      child: Column(
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(icon, size: 16, color: color),
              const SizedBox(width: 5),
              Flexible(
                child: Text(
                  label,
                  overflow: TextOverflow.ellipsis,
                  style: t.labelMedium?.copyWith(fontWeight: FontWeight.w700, letterSpacing: 0.6, color: scheme.onSurface),
                ),
              ),
              const SizedBox(width: 4),
              Text(unit, style: t.labelSmall?.copyWith(color: scheme.onSurfaceVariant)),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            value ?? '—',
            style: t.headlineMedium?.copyWith(
              fontWeight: FontWeight.w700,
              color: active ? color : scheme.onSurface,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ],
      ),
    );
  }
}

/// Botón redondo para empezar, en el centro del velocímetro.
class _GoButton extends StatelessWidget {
  const _GoButton({required this.enabled, required this.onTap});
  final bool enabled;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Center(
      child: Opacity(
        opacity: enabled ? 1 : 0.4,
        child: Container(
          width: 196,
          height: 196,
          padding: const EdgeInsets.all(4),
          decoration: const BoxDecoration(
            shape: BoxShape.circle,
            gradient: SweepGradient(colors: [speedDownColor, speedUpColor, speedDownColor]),
            boxShadow: [BoxShadow(color: Color(0x5522D3EE), blurRadius: 30, spreadRadius: 2)],
          ),
          child: Material(
            color: scheme.surfaceContainerHigh,
            shape: const CircleBorder(),
            child: InkWell(
              customBorder: const CircleBorder(),
              onTap: enabled ? onTap : null,
              child: Center(
                child: Text(
                  tr('speed.go'),
                  style: Theme.of(context).textTheme.headlineMedium?.copyWith(
                        fontWeight: FontWeight.w800,
                        letterSpacing: 2,
                        color: scheme.onSurface,
                      ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Velocímetro con aguja mientras se mide.
class _LiveGauge extends StatelessWidget {
  const _LiveGauge({required this.live});
  final SpeedProgress? live;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final t = Theme.of(context).textTheme;
    final phase = live?.phase ?? '';
    final measuring = phase == 'download' || phase == 'upload';
    final color = phase == 'upload' ? speedUpColor : speedDownColor;
    final value = measuring ? live!.mbps : 0.0;
    final String big;
    final String unit;
    if (phase == 'latency') {
      big = live!.latencyMs > 0 ? live!.latencyMs.toStringAsFixed(0) : '…';
      unit = 'ms';
    } else if (measuring) {
      big = formatMbps(value);
      unit = 'Mbit/s';
    } else {
      big = '…';
      unit = '';
    }
    final label = switch (phase) {
      'latency' => tr('speed.ping'),
      'download' => tr('speed.download'),
      'upload' => tr('speed.upload'),
      _ => '',
    };
    return TweenAnimationBuilder<double>(
      tween: Tween(end: _gaugeFraction(value)),
      duration: const Duration(milliseconds: 300),
      curve: Curves.easeOut,
      builder: (context, f, _) => LayoutBuilder(builder: (context, c) {
        final size = math.min(c.maxWidth, c.maxHeight * 1.15);
        return Center(
          child: SizedBox(
            width: size,
            height: c.maxHeight,
            child: Stack(
              children: [
                Positioned.fill(
                  child: CustomPaint(
                    painter: _GaugePainter(
                      fraction: f,
                      color: color,
                      track: scheme.onSurface.withValues(alpha: 0.08),
                      tickColor: scheme.onSurfaceVariant,
                      needle: scheme.onSurface,
                      labelStyle: t.labelSmall!.copyWith(color: scheme.onSurfaceVariant),
                      progress: live?.fraction ?? 0,
                    ),
                  ),
                ),
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: 6,
                  child: Column(
                    children: [
                      Text(
                        big,
                        style: t.displaySmall?.copyWith(
                          fontWeight: FontWeight.w800,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          if (measuring)
                            Icon(phase == 'upload' ? Icons.arrow_upward_rounded : Icons.arrow_downward_rounded,
                                size: 16, color: color),
                          const SizedBox(width: 4),
                          Text('$label  $unit'.trim(),
                              style: t.labelMedium?.copyWith(color: scheme.onSurfaceVariant, letterSpacing: 0.5)),
                        ],
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        );
      }),
    );
  }
}

/// Posición (0 a 1) de una velocidad en la escala no lineal del velocímetro.
double _gaugeFraction(double mbps) {
  if (mbps <= 0) return 0;
  final n = _gaugeTicks.length - 1;
  for (var i = 0; i < n; i++) {
    final a = _gaugeTicks[i].toDouble(), b = _gaugeTicks[i + 1].toDouble();
    if (mbps <= b) return (i + (mbps - a) / (b - a)) / n;
  }
  return 1;
}

class _GaugePainter extends CustomPainter {
  _GaugePainter({
    required this.fraction,
    required this.color,
    required this.track,
    required this.tickColor,
    required this.needle,
    required this.labelStyle,
    required this.progress,
  });

  final double fraction;
  final Color color;
  final Color track;
  final Color tickColor;
  final Color needle;
  final TextStyle labelStyle;
  final double progress;

  static const _start = math.pi * 3 / 4;
  static const _sweep = math.pi * 3 / 2;

  @override
  void paint(Canvas canvas, Size size) {
    final r = math.min(size.width / 2, size.height / 1.72) - 14;
    final c = Offset(size.width / 2, r + 14);
    final rect = Rect.fromCircle(center: c, radius: r);
    const stroke = 18.0;

    canvas.drawArc(
      rect,
      _start,
      _sweep,
      false,
      Paint()
        ..color = track
        ..style = PaintingStyle.stroke
        ..strokeWidth = stroke
        ..strokeCap = StrokeCap.round,
    );
    if (fraction > 0) {
      canvas.drawArc(
        rect,
        _start,
        _sweep * fraction,
        false,
        Paint()
          ..shader = SweepGradient(
            colors: [color.withValues(alpha: 0.25), color],
            endAngle: _sweep,
            transform: const GradientRotation(_start),
          ).createShader(rect)
          ..style = PaintingStyle.stroke
          ..strokeWidth = stroke
          ..strokeCap = StrokeCap.round,
      );
    }
    // Avance de la fase: un hilo fino por fuera del arco.
    if (progress > 0) {
      canvas.drawArc(
        Rect.fromCircle(center: c, radius: r + stroke / 2 + 6),
        _start,
        _sweep * progress.clamp(0, 1),
        false,
        Paint()
          ..color = color.withValues(alpha: 0.5)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2
          ..strokeCap = StrokeCap.round,
      );
    }

    // Marcas y cifras.
    final n = _gaugeTicks.length - 1;
    for (var i = 0; i <= n; i++) {
      final a = _start + _sweep * i / n;
      final dir = Offset(math.cos(a), math.sin(a));
      final tp = TextPainter(
        text: TextSpan(text: _gaugeTicks[i].toStringAsFixed(0), style: labelStyle),
        textDirection: TextDirection.ltr,
      )..layout();
      final pos = c + dir * (r - stroke - 16);
      tp.paint(canvas, pos - Offset(tp.width / 2, tp.height / 2));
    }

    // Aguja: triángulo afilado desde el centro.
    final a = _start + _sweep * fraction;
    final dir = Offset(math.cos(a), math.sin(a));
    final normal = Offset(-dir.dy, dir.dx);
    final tip = c + dir * (r - stroke / 2 - 4);
    final base = c + dir * 14;
    final path = Path()
      ..moveTo(tip.dx, tip.dy)
      ..lineTo((base + normal * 6).dx, (base + normal * 6).dy)
      ..lineTo((base - normal * 6).dx, (base - normal * 6).dy)
      ..close();
    canvas.drawPath(
      path,
      Paint()
        ..shader = LinearGradient(colors: [needle.withValues(alpha: 0.15), needle])
            .createShader(Rect.fromPoints(base, tip)),
    );
    canvas.drawCircle(c, 12, Paint()..color = needle.withValues(alpha: 0.9));
    canvas.drawCircle(c, 5, Paint()..color = color);
  }

  @override
  bool shouldRepaint(_GaugePainter old) =>
      old.fraction != fraction || old.color != color || old.progress != progress || old.needle != needle;
}

/// Gráfica de la velocidad momento a momento (bajada y subida).
class _LiveChart extends StatelessWidget {
  const _LiveChart({required this.down, required this.up});
  final List<double> down;
  final List<double> up;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      height: 86,
      margin: const EdgeInsets.only(top: 6),
      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 6),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: scheme.outlineVariant.withValues(alpha: 0.35)),
      ),
      child: CustomPaint(
        size: Size.infinite,
        painter: _ChartPainter(down: down, up: up, grid: scheme.outlineVariant.withValues(alpha: 0.25)),
      ),
    );
  }
}

class _ChartPainter extends CustomPainter {
  _ChartPainter({required this.down, required this.up, required this.grid});
  final List<double> down;
  final List<double> up;
  final Color grid;

  @override
  void paint(Canvas canvas, Size size) {
    final gp = Paint()
      ..color = grid
      ..strokeWidth = 1;
    for (var i = 1; i < 4; i++) {
      final y = size.height * i / 4;
      canvas.drawLine(Offset(0, y), Offset(size.width, y), gp);
    }
    final top = [...down, ...up].fold<double>(1, math.max) * 1.15;
    void series(List<double> v, Color color) {
      if (v.length < 2) return;
      final step = size.width / (math.max(v.length, _samplesPerPhase) - 1);
      final line = Path();
      for (var i = 0; i < v.length; i++) {
        final p = Offset(i * step, size.height - v[i] / top * size.height);
        i == 0 ? line.moveTo(p.dx, p.dy) : line.lineTo(p.dx, p.dy);
      }
      final area = Path.from(line)
        ..lineTo((v.length - 1) * step, size.height)
        ..lineTo(0, size.height)
        ..close();
      canvas.drawPath(
        area,
        Paint()
          ..shader = LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [color.withValues(alpha: 0.35), color.withValues(alpha: 0.02)],
          ).createShader(Offset.zero & size),
      );
      canvas.drawPath(
        line,
        Paint()
          ..color = color
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2
          ..strokeJoin = StrokeJoin.round,
      );
    }

    series(down, speedDownColor);
    series(up, speedUpColor);
  }

  @override
  bool shouldRepaint(_ChartPainter old) => old.down.length != down.length || old.up.length != up.length;
}

/// Comparación por la VPN frente a sin VPN, con barras.
class _Comparison extends StatelessWidget {
  const _Comparison({required this.vpn, required this.direct});
  final SpeedResult vpn;
  final SpeedResult direct;

  @override
  Widget build(BuildContext context) {
    int pct(double a, double b) => b <= 0 ? 0 : (a / b * 100).round();
    return SectionCard(
      title: tr('speed.compare_title'),
      subtitle: tr('speed.kept', {'down': pct(vpn.downMbps, direct.downMbps), 'up': pct(vpn.upMbps, direct.upMbps)}),
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
      children: [
        _BarPair(
          label: tr('speed.download'),
          unit: 'Mbit/s',
          vpn: vpn.downMbps,
          direct: direct.downMbps,
          color: speedDownColor,
          format: formatMbps,
        ),
        _BarPair(
          label: tr('speed.upload'),
          unit: 'Mbit/s',
          vpn: vpn.upMbps,
          direct: direct.upMbps,
          color: speedUpColor,
          format: formatMbps,
        ),
        _BarPair(
          label: tr('speed.ping'),
          unit: 'ms',
          vpn: vpn.latencyMs,
          direct: direct.latencyMs,
          color: const Color(0xFFF59E0B),
          format: (v) => v.toStringAsFixed(0),
        ),
      ],
    );
  }
}

class _BarPair extends StatelessWidget {
  const _BarPair({
    required this.label,
    required this.unit,
    required this.vpn,
    required this.direct,
    required this.color,
    required this.format,
  });
  final String label;
  final String unit;
  final double vpn;
  final double direct;
  final Color color;
  final String Function(double) format;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final t = Theme.of(context).textTheme;
    final top = math.max(math.max(vpn, direct), 0.001);
    Widget bar(String name, double v, double alpha) => Padding(
          padding: const EdgeInsets.only(top: 4),
          child: Row(
            children: [
              SizedBox(
                width: 96,
                child: Text(name, overflow: TextOverflow.ellipsis, style: t.labelSmall?.copyWith(color: scheme.onSurfaceVariant)),
              ),
              Expanded(
                child: LayoutBuilder(
                  builder: (context, c) => Stack(
                    children: [
                      Container(
                        height: 10,
                        decoration: BoxDecoration(
                          color: scheme.onSurface.withValues(alpha: 0.06),
                          borderRadius: BorderRadius.circular(5),
                        ),
                      ),
                      AnimatedContainer(
                        duration: const Duration(milliseconds: 500),
                        curve: Curves.easeOutCubic,
                        height: 10,
                        width: c.maxWidth * (v / top).clamp(0.0, 1.0),
                        decoration: BoxDecoration(
                          color: color.withValues(alpha: alpha),
                          borderRadius: BorderRadius.circular(5),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              SizedBox(
                width: 104,
                child: Text(
                  '${format(v)} $unit',
                  textAlign: TextAlign.right,
                  style: t.labelMedium?.copyWith(fontWeight: FontWeight.w600),
                ),
              ),
            ],
          ),
        );
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label, style: t.labelMedium?.copyWith(fontWeight: FontWeight.w700, letterSpacing: 0.5)),
          bar(tr('speed.via_vpn'), vpn, 1),
          bar(tr('speed.direct'), direct, 0.45),
        ],
      ),
    );
  }
}

/// Mediciones anteriores.
class _History extends StatelessWidget {
  const _History({required this.state});
  final AppState state;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final t = Theme.of(context).textTheme;
    final list = state.speedHistory;
    Widget numbers(String label, SpeedResult? r) => r == null
        ? const SizedBox.shrink()
        : Padding(
            padding: const EdgeInsets.only(top: 2),
            child: Wrap(
              spacing: 12,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                SizedBox(width: 86, child: Text(label, style: t.labelSmall?.copyWith(color: scheme.onSurfaceVariant))),
                Text('↓ ${formatMbps(r.downMbps)}', style: t.bodySmall?.copyWith(color: speedDownColor, fontWeight: FontWeight.w600)),
                Text('↑ ${formatMbps(r.upMbps)}', style: t.bodySmall?.copyWith(color: speedUpColor, fontWeight: FontWeight.w600)),
                Text('${r.latencyMs.toStringAsFixed(0)} ms', style: t.bodySmall),
              ],
            ),
          );
    return SectionCard(
      title: tr('speed.history'),
      subtitle: list.isEmpty ? tr('speed.history_empty') : tr('speed.history_unit'),
      trailing: list.isEmpty
          ? null
          : TextButton.icon(
              onPressed: state.speedRunning ? null : state.clearSpeedHistory,
              icon: const Icon(Icons.delete_outline_rounded, size: 18),
              label: Text(tr('speed.history_clear')),
            ),
      children: [
        for (final r in list.take(10))
          ListTile(
            leading: Icon(r.vpn != null ? Icons.vpn_lock_rounded : Icons.public_rounded, color: scheme.primary),
            title: Text(
              r.tunnel == null ? formatDate(r.at) : '${formatDate(r.at)} · ${r.tunnel}',
              style: const TextStyle(fontWeight: FontWeight.w600),
            ),
            subtitle: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [numbers(tr('speed.via_vpn'), r.vpn), numbers(tr('speed.direct'), r.direct)],
            ),
          ),
      ],
    );
  }
}
