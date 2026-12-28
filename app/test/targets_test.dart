import 'dart:io';

import 'package:cucu_vpn/daemon_client.dart';
import 'package:cucu_vpn/i18n.dart';
import 'package:cucu_vpn/targets.dart';
import 'package:cucu_vpn/vpn_state.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

class _FakeDaemonClient extends DaemonClient {
  final List<List<String>> pushedTargets = [];
  List<String>? connectedTargets;

  @override
  Future<VpnStatus> status() async => const VpnStatus(state: VpnState.connected, tunnel: 'Casa');

  @override
  Future<List<String>> setTargets(List<String> targets) async {
    pushedTargets.add(List<String>.from(targets));
    return const [];
  }

  @override
  Future<VpnStatus> connect(
    String name,
    String config,
    List<String> targets, {
    List<Map<String, Object?>>? apps,
  }) async {
    connectedTargets = List<String>.from(targets);
    return VpnStatus(state: VpnState.connected, tunnel: name);
  }

  @override
  Future<int> setApps(List<Map<String, Object?>> apps) async => 0;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('interpreta lo mismo que el servicio', () {
    final casos = {
      'root@203.0.113.5': ('ip', '203.0.113.5'),
      'ssh://root@203.0.113.5:2222': ('ip', '203.0.113.5'),
      '203.0.113.5:22': ('ip', '203.0.113.5'),
      '10.20.0.0/16': ('net', '10.20.0.0/16'),
      '203.0.113.5/32': ('ip', '203.0.113.5'),
      '[2001:db8::1]:443': ('ip', '2001:db8::1'),
      'https://Dominio.com/ruta?x=1': ('domain', 'dominio.com'),
      'https://usuario@www.dominio.com/': ('domain', 'www.dominio.com'),
      'dominio.com/ruta': ('domain', 'dominio.com'),
      '*.dominio.com': ('domain', 'dominio.com'),
    };
    casos.forEach((entrada, esperado) {
      final t = ExcludedTarget.parse(entrada);
      expect(t, isNotNull, reason: entrada);
      expect((t!.kind, t.value), esperado, reason: entrada);
    });
    for (final malo in ['', 'hola', 'http://', 'dominio..com', '-a.com', '10.0.0.0/40', '2001:db8::/200']) {
      expect(ExcludedTarget.parse(malo), isNull, reason: malo);
    }
  });

  test('pausar, reanudar, persistir y conectar solo envía direcciones activas', () async {
    final tmp = await Directory.systemTemp.createTemp('cucuvpn_targets_');
    try {
      await CucuI18n.instance.init(savedCode: 'es');
      final client = _FakeDaemonClient();
      final s = AppState(dataDir: tmp, client: client);
      await s.init();

      await s.addTarget('198.51.100.42');
      await s.addTarget('dominio.com');
      expect(s.excludedTargets, ['198.51.100.42', 'dominio.com']);
      expect(s.activeTargets, ['198.51.100.42', 'dominio.com']);
      expect(client.pushedTargets.last, ['198.51.100.42', 'dominio.com']);

      // Pausar la IP: sigue en la lista, pero deja de enviarse al servicio.
      await s.setTargetPaused('198.51.100.42', true);
      expect(s.isTargetPaused('198.51.100.42'), isTrue);
      expect(s.excludedTargets, ['198.51.100.42', 'dominio.com']);
      expect(s.activeTargets, ['dominio.com']);
      expect(client.pushedTargets.last, ['dominio.com']);

      // Al conectar, solo se envían las activas.
      final conf = File(p.join(s.tunnelsDir.path, 'Casa.conf'))..writeAsStringSync('[Interface]\n');
      expect(conf.existsSync(), isTrue);
      s.tunnels = [TunnelFile(conf)];
      s.selectTunnel('Casa');
      await s.connect();
      expect(client.connectedTargets, ['dominio.com']);

      s.dispose();

      // Al recargar ajustes.json, la pausa se conserva.
      final client2 = _FakeDaemonClient();
      final s2 = AppState(dataDir: tmp, client: client2);
      await s2.init();
      expect(s2.excludedTargets, ['198.51.100.42', 'dominio.com']);
      expect(s2.isTargetPaused('198.51.100.42'), isTrue);
      expect(s2.activeTargets, ['dominio.com']);

      // Reanudar vuelve a enviarla al servicio.
      await s2.setTargetPaused('198.51.100.42', false);
      expect(s2.isTargetPaused('198.51.100.42'), isFalse);
      expect(s2.activeTargets, ['198.51.100.42', 'dominio.com']);
      expect(client2.pushedTargets.last, ['198.51.100.42', 'dominio.com']);

      // Eliminar una dirección pausada limpia también el estado de pausa.
      await s2.setTargetPaused('dominio.com', true);
      await s2.removeTarget('dominio.com');
      expect(s2.pausedTargets, isEmpty);
      expect(s2.activeTargets, ['198.51.100.42']);
      s2.dispose();
    } finally {
      await tmp.delete(recursive: true);
    }
  });
}
