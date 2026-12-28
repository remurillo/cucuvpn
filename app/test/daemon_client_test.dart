import 'package:cucu_vpn/daemon_client.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('estado bloqueado con opciones', () {
    final s = VpnStatus.fromJson({
      'state': 'blocked',
      'tunnel': 'Casa',
      'error': 'Se ha perdido el túnel',
      'options': {'killSwitch': true, 'allowLan': false, 'mode': 'include'},
    });
    expect(s.state, VpnState.blocked);
    expect(s.options.killSwitch, isTrue);
    expect(s.options.allowLan, isFalse);
    expect(s.options.includeMode, isTrue);
  });

  test('sin opciones: valores por defecto', () {
    final s = VpnStatus.fromJson({'state': 'disconnected'});
    expect(s.options.killSwitch, isFalse);
    expect(s.options.allowLan, isTrue);
    expect(s.options.mode, 'exclude');
    expect(s.options.copyWith(mode: 'include').toJson(), {'killSwitch': false, 'allowLan': true, 'mode': 'include'});
  });

  test('resultado del test de velocidad', () {
    final r = SpeedResult.fromJson({'path': 'vpn', 'latencyMs': 38.6, 'downMbps': 33.7, 'upMbps': 168});
    expect(r.path, 'vpn');
    expect(r.upMbps, 168.0);
  });
}
