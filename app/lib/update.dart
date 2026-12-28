import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:ed25519_edwards/ed25519_edwards.dart' as ed;
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;

import 'i18n.dart';

import 'screens/home.dart' show appVersion;

/// Actualizaciones de CucuVPN desde su repositorio oficial.
///
/// https://repo.cucusoftware.com/vpn/app/ sirve un manifiesto por formato de paquete:
/// `latest-linux-amd64-deb.json` y `latest-linux-amd64-rpm.json`, firmados con Ed25519 (`.sig`, 64 bytes),
/// con la versión y el SHA-256 del paquete. La clave privada no forma parte del repositorio; aquí solo va
/// la pública. Sin firma válida no se hace caso al manifiesto, y lo descargado tiene que coincidir con su SHA-256.
const updateServer = String.fromEnvironment('UPDATE_SERVER', defaultValue: 'https://repo.cucusoftware.com/vpn/app/');

/// Formato de paquete Linux inyectado al compilar (`deb` por defecto, `rpm` en Fedora).
const linuxPkgFormat = String.fromEnvironment('LINUX_PKG', defaultValue: 'deb');

/// Clave pública Ed25519 con la que se firman las versiones.
const updatePublicKey = '5ce0c5024a7415c8c0192c139db2f5b11841e46121ac6eea1e394c65a8df8da4';

const _installDir = '/opt/cucu-vpn/';
const _maxPackage = 300 << 20;

/// Plataforma de esta instalación, o null si no se actualiza sola (depuración, compilada a mano…).
String? updatePlatform() {
  final forced = Platform.environment['CUCU_UPDATE_PLATFORM'];
  if (forced != null && forced.isNotEmpty) return forced;
  if (!kReleaseMode) return null;
  if (Platform.isLinux && Platform.resolvedExecutable.startsWith(_installDir)) {
    return 'linux-amd64-$linuxPkgFormat';
  }
  return null;
}

/// "1.14.3" → [1, 14, 3]; lo que no es número cuenta como 0.
List<int> _parts(String v) {
  final l = v.trim().split(RegExp(r'[.+-]')).take(3).map((x) => int.tryParse(x) ?? 0).toList();
  while (l.length < 3) {
    l.add(0);
  }
  return l;
}

/// ¿Es [nueva] posterior a [actual]?
bool isNewerVersion(String nueva, String actual) {
  final a = _parts(nueva), b = _parts(actual);
  for (var i = 0; i < 3; i++) {
    if (a[i] != b[i]) return a[i] > b[i];
  }
  return false;
}

Uint8List _hex(String h) =>
    Uint8List.fromList([for (var i = 0; i < h.length; i += 2) int.parse(h.substring(i, i + 2), radix: 16)]);

class UpdateInfo {
  const UpdateInfo({required this.version, required this.notes, required this.name, required this.sha256, required this.size});
  final String version;
  final String notes;
  final String name;
  final String sha256;
  final int size;
}

/// Comprueba la firma y lee el manifiesto. Lanza una excepción si algo no cuadra.
UpdateInfo verifyManifest(Uint8List json, Uint8List sig, {String publicKey = updatePublicKey}) {
  if (sig.length != 64 || !ed.verify(ed.PublicKey(_hex(publicKey)), json, sig)) {
    throw Exception(tr('update.bad_signature'));
  }
  final m = jsonDecode(utf8.decode(json));
  if (m is! Map || m['version'] is! String || m['file'] is! Map) throw Exception('manifiesto de actualización dañado');
  final f = m['file'] as Map;
  final name = f['name'], hash = f['sha256'], size = f['size'];
  final nameOk = name is String && RegExp(r'^[A-Za-z0-9][A-Za-z0-9._-]{0,127}$').hasMatch(name);
  if (!nameOk || hash is! String || !RegExp(r'^[0-9a-fA-F]{64}$').hasMatch(hash) || size is! int || size <= 0 || size > _maxPackage) {
    throw Exception('manifiesto de actualización dañado');
  }
  return UpdateInfo(version: m['version'] as String, notes: '${m['notes'] ?? ''}', name: name, sha256: hash.toLowerCase(), size: size);
}

/// Busca versión nueva al arrancar (al minuto) y cada 6 horas, salvo que se desactive en Ajustes.
/// [supportDir] guarda `actualizaciones.json` (si se buscan o no); [downloadDir], el paquete mientras se instala.
class Updater extends ChangeNotifier {
  Updater({
    required this.supportDir,
    required this.downloadDir,
    this.server = updateServer,
    this.publicKey = updatePublicKey,
    String? platform,
  }) : platform = platform ?? updatePlatform();

  final Directory supportDir;
  final Directory downloadDir;
  final String server;
  final String publicKey;
  final String? platform;

  UpdateInfo? available;
  DateTime? lastCheck;
  String? lastError;
  bool enabled = true;
  bool installing = false;
  double? progress;
  Timer? _timer;
  Timer? _first;

  bool get supported => platform != null;
  File get _prefs => File(p.join(supportDir.path, 'actualizaciones.json'));

  void start() {
    try {
      enabled = (jsonDecode(_prefs.readAsStringSync()) as Map)['enabled'] != false;
    } catch (_) {
      enabled = true;
    }
    _schedule();
  }

  void _schedule() {
    _first?.cancel();
    _timer?.cancel();
    _first = _timer = null;
    if (!supported || !enabled) return;
    _first = Timer(const Duration(minutes: 1), () => check().catchError((_) => null));
    _timer = Timer.periodic(const Duration(hours: 6), (_) => check().catchError((_) => null));
  }

  void setEnabled(bool on) {
    enabled = on;
    if (!on) available = null;
    try {
      _prefs.parent.createSync(recursive: true);
      _prefs.writeAsStringSync(jsonEncode({'enabled': on}));
    } catch (_) {}
    _schedule();
    notifyListeners();
  }

  Future<Uint8List> _fetch(http.Client c, String url, int max) async {
    final r = await c.get(Uri.parse(url)).timeout(const Duration(seconds: 20));
    if (r.statusCode != 200) throw Exception('HTTP ${r.statusCode}');
    if (r.bodyBytes.length > max) throw Exception('respuesta demasiado grande');
    return r.bodyBytes;
  }

  /// Devuelve la versión nueva, o null si está al día.
  Future<UpdateInfo?> check() async {
    final plat = platform;
    if (plat == null) return null;
    final c = http.Client();
    try {
      final json = await _fetch(c, '${server}latest-$plat.json', 64 << 10);
      final sig = await _fetch(c, '${server}latest-$plat.json.sig', 1 << 10);
      final m = verifyManifest(json, sig, publicKey: publicKey);
      available = isNewerVersion(m.version, appVersion) ? m : null;
      lastError = null;
      return available;
    } catch (e) {
      lastError = '$e';
      debugPrint('cucu: actualización: $e');
      rethrow;
    } finally {
      lastCheck = DateTime.now();
      c.close();
      notifyListeners();
    }
  }

  /// Descarga el paquete comprobando tamaño y SHA-256. Devuelve la ruta.
  @visibleForTesting
  Future<File> download(UpdateInfo u) => _download(u);

  Future<File> _download(UpdateInfo u) async {
    await downloadDir.create(recursive: true);
    final dest = File(p.join(downloadDir.path, u.name));
    final part = File('${dest.path}.part');
    final c = http.Client();
    IOSink? out;
    try {
      final r = await c.send(http.Request('GET', Uri.parse('$server${u.name}')));
      if (r.statusCode != 200) throw Exception('HTTP ${r.statusCode}');
      out = part.openWrite();
      final sink = _DigestSink();
      final hasher = sha256.startChunkedConversion(sink);
      var n = 0;
      await for (final chunk in r.stream) {
        n += chunk.length;
        if (n > u.size) throw Exception('la descarga es más grande de lo esperado');
        hasher.add(chunk);
        out.add(chunk);
        progress = n / u.size;
        notifyListeners();
      }
      await out.close();
      out = null;
      hasher.close();
      if (n != u.size || sink.value.toString() != u.sha256) {
        throw Exception(tr('update.bad_download'));
      }
      return await part.rename(dest.path);
    } catch (_) {
      await out?.close();
      if (await part.exists()) await part.delete();
      rethrow;
    } finally {
      c.close();
    }
  }

  /// Descarga, comprueba e instala: pide la contraseña (pkexec), apt-get o dnf instalan el paquete (su
  /// postinst reinicia el servicio cucu-vpnd, que vuelve a levantar el túnel) y se abre la versión nueva.
  Future<void> install() async {
    final u = available;
    if (u == null || installing) return;
    installing = true;
    progress = 0;
    notifyListeners();
    try {
      final file = await _download(u);
      // apt-get (Ubuntu/Debian) o dnf (Fedora) instalan el paquete local y resuelven dependencias.
      final pkgCmd = linuxPkgFormat == 'rpm'
          ? ['dnf', 'install', '-y', file.path]
          : ['apt-get', 'install', '-y', file.path];
      final r = await Process.run('pkexec', pkgCmd);
      try {
        await file.delete();
      } catch (_) {}
      if (r.exitCode == 126 || r.exitCode == 127) throw Exception(tr('update.cancelled'));
      if (r.exitCode != 0) throw Exception('${tr('update.install_failed')}: ${r.stderr}'.trim());
      // Arranca la versión nueva cuando esta haya cerrado.
      await Process.start('sh', ['-c', 'sleep 2; exec ${_installDir}cucu_vpn'], mode: ProcessStartMode.detached);
      exit(0);
    } finally {
      installing = false;
      progress = null;
      notifyListeners();
    }
  }
}

class _DigestSink implements Sink<Digest> {
  Digest? value;
  @override
  void add(Digest data) => value = data;
  @override
  void close() {}
}

/// El de la app (lo crea main.dart); null en los tests.
Updater? appUpdater;
