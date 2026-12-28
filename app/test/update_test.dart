import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:cucu_vpn/update.dart';
import 'package:ed25519_edwards/ed25519_edwards.dart' as ed;
import 'package:flutter_test/flutter_test.dart';

// Manifiesto de prueba firmado con un par de claves Ed25519 efímero (solo para tests).
// Anuncia la versión 9.9.9 con un «paquete» de 300 000 bytes (i % 251).
final _paquete = Uint8List.fromList(List.generate(300000, (i) => i % 251));

String _toHex(List<int> bytes) => bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();

(Uint8List json, Uint8List sig, String pubHex) _signedFixture() {
  final kp = ed.generateKey();
  final hash = sha256.convert(_paquete).toString();
  final json = Uint8List.fromList(utf8.encode(jsonEncode({
    'version': '9.9.9',
    'notes': 'Prueba',
    'published': 0,
    'file': {'name': 'cucu-vpn_9.9.9_amd64.deb', 'sha256': hash, 'size': _paquete.length},
  })));
  final sig = ed.sign(kp.privateKey, json);
  return (json, sig, _toHex(kp.publicKey.bytes));
}

void main() {
  test('Actualizaciones: comparación de versiones', () {
    expect(isNewerVersion('1.0.2', '1.0.1'), isTrue);
    expect(isNewerVersion('1.0.10', '1.0.9'), isTrue);
    expect(isNewerVersion('2.0', '1.99.99'), isTrue);
    expect(isNewerVersion('1.0.1', '1.0.1'), isFalse);
    expect(isNewerVersion('1.0.0', '1.0.1'), isFalse);
  });

  test('Actualizaciones: acepta el manifiesto firmado y rechaza uno cambiado o con otra clave', () {
    final (json, sig, pubHex) = _signedFixture();
    final m = verifyManifest(json, sig, publicKey: pubHex);
    expect(m.version, '9.9.9');
    expect(m.size, 300000);

    final cambiado = Uint8List.fromList(json)..[json.indexOf('9'.codeUnitAt(0))] = '8'.codeUnitAt(0);
    expect(() => verifyManifest(cambiado, sig, publicKey: pubHex), throwsException);
    expect(() => verifyManifest(json, Uint8List(64), publicKey: pubHex), throwsException);
    // Una firma hecha con otra clave no pasa con la clave pública de producción.
    expect(() => verifyManifest(json, sig), throwsException);
  });

  test('Actualizaciones: busca, descarga y comprueba el SHA-256 (y rechaza un paquete cambiado)', () async {
    final (json, sig, pubHex) = _signedFixture();
    var paquete = _paquete;
    final srv = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    srv.listen((req) {
      final nombre = req.uri.pathSegments.last;
      if (nombre == 'latest-linux-amd64-deb.json') {
        req.response.add(json);
      } else if (nombre == 'latest-linux-amd64-deb.json.sig') {
        req.response.add(sig);
      } else if (nombre == 'cucu-vpn_9.9.9_amd64.deb') {
        req.response.add(paquete);
      } else {
        req.response.statusCode = 404;
      }
      req.response.close();
    });
    final tmp = await Directory.systemTemp.createTemp('cucuvpn-update-test');
    try {
      final u = Updater(
        supportDir: tmp,
        downloadDir: Directory('${tmp.path}/descargas'),
        server: 'http://127.0.0.1:${srv.port}/',
        publicKey: pubHex,
        platform: 'linux-amd64-deb',
      );
      final info = await u.check();
      expect(info?.version, '9.9.9');
      expect(u.available, isNotNull);
      final f = await u.download(info!);
      expect(await f.length(), 300000);

      // Mismo tamaño, otro contenido: no coincide el SHA-256.
      paquete = Uint8List.fromList(List.generate(300000, (i) => (i + 1) % 251));
      await f.delete();
      await expectLater(u.download(info), throwsException);
      expect(Directory('${tmp.path}/descargas').listSync(), isEmpty);

      // Desactivado: se guarda y se olvida la versión nueva.
      u.setEnabled(false);
      expect(u.available, isNull);
      final otra = Updater(supportDir: tmp, downloadDir: tmp, publicKey: pubHex, platform: 'linux-amd64-deb')..start();
      expect(otra.enabled, isFalse);
    } finally {
      await srv.close(force: true);
      await tmp.delete(recursive: true);
    }
  });
}
