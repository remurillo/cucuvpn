import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'i18n.dart';

/// Socket del servicio cucu-vpnd (ver daemon/internal/ipc).
const daemonSocketPath = '/run/cucu-vpn/cucu-vpnd.sock';

/// Estado del túnel según el servicio.
/// blocked: el túnel no está y el kill switch impide que salga el tráfico.
enum VpnState { unavailable, disconnected, connecting, connected, error, blocked }

/// Ajustes de red que guarda el servicio (ver ipc.Options).
class VpnOptions {
  const VpnOptions({this.killSwitch = false, this.allowLan = true, this.mode = 'exclude'});

  factory VpnOptions.fromJson(Map<String, dynamic>? j) => j == null
      ? const VpnOptions()
      : VpnOptions(
          killSwitch: j['killSwitch'] as bool? ?? false,
          allowLan: j['allowLan'] as bool? ?? true,
          mode: j['mode'] == 'include' ? 'include' : 'exclude',
        );

  /// Bloquear Internet si se cae la VPN.
  final bool killSwitch;

  /// Permitir la red local (impresoras, NAS...).
  final bool allowLan;

  /// 'exclude': todo por la VPN menos lo seleccionado. 'include': solo lo seleccionado.
  final String mode;

  bool get includeMode => mode == 'include';

  VpnOptions copyWith({bool? killSwitch, bool? allowLan, String? mode}) => VpnOptions(
        killSwitch: killSwitch ?? this.killSwitch,
        allowLan: allowLan ?? this.allowLan,
        mode: mode ?? this.mode,
      );

  Map<String, Object> toJson() => {'killSwitch': killSwitch, 'allowLan': allowLan, 'mode': mode};
}

/// Resultado del test de velocidad por un camino ('vpn' o 'direct').
class SpeedResult {
  const SpeedResult({required this.path, required this.latencyMs, required this.downMbps, required this.upMbps});
  SpeedResult.fromJson(Map<String, dynamic> j)
      : path = j['path'] as String? ?? '',
        latencyMs = (j['latencyMs'] as num? ?? 0).toDouble(),
        downMbps = (j['downMbps'] as num? ?? 0).toDouble(),
        upMbps = (j['upMbps'] as num? ?? 0).toDouble();

  Map<String, Object> toJson() => {'path': path, 'latencyMs': latencyMs, 'downMbps': downMbps, 'upMbps': upMbps};

  final String path;
  final double latencyMs;
  final double downMbps;
  final double upMbps;
}

/// Avance del test de velocidad en curso (para el velocímetro en vivo).
class SpeedProgress {
  const SpeedProgress({
    this.running = false,
    this.path = '',
    this.phase = '',
    this.fraction = 0,
    this.mbps = 0,
    this.latencyMs = 0,
    this.downMbps = 0,
    this.upMbps = 0,
  });
  SpeedProgress.fromJson(Map<String, dynamic> j)
      : running = j['running'] as bool? ?? false,
        path = j['path'] as String? ?? '',
        phase = j['phase'] as String? ?? '',
        fraction = (j['fraction'] as num? ?? 0).toDouble(),
        mbps = (j['mbps'] as num? ?? 0).toDouble(),
        latencyMs = (j['latencyMs'] as num? ?? 0).toDouble(),
        downMbps = (j['downMbps'] as num? ?? 0).toDouble(),
        upMbps = (j['upMbps'] as num? ?? 0).toDouble();

  final bool running;

  /// 'vpn' o 'direct'.
  final String path;

  /// 'latency', 'download', 'upload' o 'done'.
  final String phase;
  final double fraction;
  final double mbps;
  final double latencyMs;
  final double downMbps;
  final double upMbps;
}

class PeerInfo {
  PeerInfo.fromJson(Map<String, dynamic> j)
      : publicKey = j['publicKey'] as String? ?? '',
        endpoint = j['endpoint'] as String? ?? '',
        lastHandshake = (j['lastHandshake'] as num? ?? 0).toInt(),
        rxBytes = (j['rxBytes'] as num? ?? 0).toInt(),
        txBytes = (j['txBytes'] as num? ?? 0).toInt();

  final String publicKey;
  final String endpoint;

  /// Segundos Unix del último saludo (0 si nunca).
  final int lastHandshake;
  final int rxBytes;
  final int txBytes;

  DateTime? get handshakeAt =>
      lastHandshake > 0 ? DateTime.fromMillisecondsSinceEpoch(lastHandshake * 1000) : null;
}

class VpnStatus {
  const VpnStatus({
    required this.state,
    this.tunnel,
    this.addresses = const [],
    this.dns = const [],
    this.since,
    this.peers = const [],
    this.error,
    this.warnings = const [],
    this.splitMode,
    this.excludedCount = 0,
    this.excludedNets = 0,
    this.excludedDomains = 0,
    this.domainIps = 0,
    this.options = const VpnOptions(),
    this.obfuscation,
  });

  factory VpnStatus.fromJson(Map<String, dynamic> j) {
    final s = j['state'] as String? ?? 'disconnected';
    return VpnStatus(
      state: VpnState.values.firstWhere((v) => v.name == s, orElse: () => VpnState.error),
      tunnel: j['tunnel'] as String?,
      addresses: _strings(j['addresses']),
      dns: _strings(j['dns']),
      since: (j['since'] as num?) != null && (j['since'] as num) > 0
          ? DateTime.fromMillisecondsSinceEpoch((j['since'] as num).toInt() * 1000)
          : null,
      peers: [
        for (final p in (j['peers'] as List? ?? const []))
          PeerInfo.fromJson(Map<String, dynamic>.from(p as Map)),
      ],
      error: trService(j['errorMsg']) ?? j['error'] as String?,
      warnings: trServiceList(j['warningMsgs'], j['warnings']),
      splitMode: j['splitMode'] as String?,
      excludedCount: (j['excludedCount'] as num? ?? 0).toInt(),
      excludedNets: (j['excludedNets'] as num? ?? 0).toInt(),
      excludedDomains: (j['excludedDomains'] as num? ?? 0).toInt(),
      domainIps: (j['domainIps'] as num? ?? 0).toInt(),
      options: VpnOptions.fromJson(j['options'] == null ? null : Map<String, dynamic>.from(j['options'] as Map)),
      obfuscation: j['obfuscation'] as String?,
    );
  }

  static const unavailable = VpnStatus(state: VpnState.unavailable);

  final VpnState state;
  final String? tunnel;
  final List<String> addresses;
  final List<String> dns;
  final DateTime? since;
  final List<PeerInfo> peers;
  final String? error;
  final List<String> warnings;
  final String? splitMode;
  final int excludedCount;

  /// Direcciones excluidas que tiene cargadas el servicio, e IPs aprendidas de dominios.
  final int excludedNets;
  final int excludedDomains;
  final int domainIps;

  /// Kill switch, red local y modo, tal como los tiene el servicio.
  final VpnOptions options;

  /// Servidor de la ofuscación por HTTPS («host:puerto») si el túnel la usa.
  final String? obfuscation;

  int get rxBytes => peers.fold(0, (a, p) => a + p.rxBytes);
  int get txBytes => peers.fold(0, (a, p) => a + p.txBytes);

  DateTime? get lastHandshake {
    DateTime? best;
    for (final p in peers) {
      final h = p.handshakeAt;
      if (h != null && (best == null || h.isAfter(best))) best = h;
    }
    return best;
  }
}

List<String> _strings(Object? v) => [for (final e in (v as List? ?? const [])) '$e'];

class ExcludedProc {
  ExcludedProc.fromJson(Map<String, dynamic> j)
      : pid = (j['pid'] as num).toInt(),
        comm = j['comm'] as String? ?? '',
        exe = j['exe'] as String? ?? '';
  final int pid;
  final String comm;
  final String exe;
}

class DaemonException implements Exception {
  DaemonException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// Cliente del servicio: una petición JSON por conexión.
class DaemonClient {
  /// CUCU_VPN_SOCKET permite apuntar a otro socket (pruebas y capturas).
  DaemonClient({String? socketPath})
      : socketPath = socketPath ?? Platform.environment['CUCU_VPN_SOCKET'] ?? daemonSocketPath;
  final String socketPath;

  Future<Map<String, dynamic>> _call(Map<String, Object?> req, {Duration timeout = const Duration(seconds: 10)}) async {
    Socket socket;
    try {
      socket = await Socket.connect(
        InternetAddress(socketPath, type: InternetAddressType.unix),
        0,
        timeout: const Duration(seconds: 3),
      );
    } on SocketException {
      throw DaemonException(
        tr('daemon.unavailable'),
      );
    }
    try {
      socket.write('${jsonEncode(req)}\n');
      await socket.flush();
      final text = await utf8.decoder.bind(socket).join().timeout(timeout);
      final resp = jsonDecode(text) as Map<String, dynamic>;
      if (resp['ok'] != true) {
        throw DaemonException(trService(resp['errorMsg']) ?? resp['error'] as String? ?? tr('daemon.unknown_error'));
      }
      return resp;
    } on TimeoutException {
      throw DaemonException(tr('daemon.timeout'));
    } on FormatException {
      throw DaemonException(tr('daemon.bad_response'));
    } finally {
      socket.destroy();
    }
  }

  Future<VpnStatus> status() async {
    try {
      final r = await _call({'cmd': 'status'}, timeout: const Duration(seconds: 4));
      return VpnStatus.fromJson(Map<String, dynamic>.from(r['status'] as Map));
    } on DaemonException {
      return VpnStatus.unavailable;
    }
  }

  /// Comprueba un fichero .conf y devuelve los avisos.
  Future<List<String>> validate(String config) async {
    final r = await _call({'cmd': 'validate', 'config': config});
    return trServiceList(r['warningMsgs'], r['warnings']);
  }

  /// Conecta (polkit puede pedir contraseña: se da margen).
  Future<VpnStatus> connect(
    String name,
    String config,
    List<String> targets, {
    List<Map<String, Object?>>? apps,
  }) async {
    final r = await _call(
      {'cmd': 'connect', 'name': name, 'config': config, 'targets': targets, 'apps': apps},
      timeout: const Duration(minutes: 2),
    );
    return VpnStatus.fromJson(Map<String, dynamic>.from(r['status'] as Map));
  }

  /// Envía al servicio las reglas de aplicaciones elegidas para que vigile sus
  /// procesos nuevos y reconcilie los ya abiertos. Devuelve cuántos procesos se movieron.
  Future<int> setApps(List<Map<String, Object?>> apps) async {
    final r = await _call({'cmd': 'set-apps', 'apps': apps}, timeout: const Duration(seconds: 30));
    return (r['moved'] as num?)?.toInt() ?? 0;
  }

  /// Cambia las IPs, redes y dominios excluidos. Devuelve avisos de entradas no válidas.
  Future<List<String>> setTargets(List<String> targets) async {
    final r = await _call({'cmd': 'set-targets', 'targets': targets}, timeout: const Duration(minutes: 2));
    return trServiceList(r['warningMsgs'], r['warnings']);
  }

  /// Cambia kill switch, red local y modo; se aplican en el acto.
  Future<VpnStatus> setOptions(VpnOptions o) async {
    final r = await _call({'cmd': 'set-options', 'options': o.toJson()}, timeout: const Duration(minutes: 2));
    return VpnStatus.fromJson(Map<String, dynamic>.from(r['status'] as Map));
  }

  /// Mide latencia y velocidad por la VPN ('vpn') o por fuera ('direct').
  Future<SpeedResult> speedTest(String path) async {
    final r = await _call({'cmd': 'speedtest', 'path': path}, timeout: const Duration(seconds: 90));
    return SpeedResult.fromJson(Map<String, dynamic>.from(r['speed'] as Map));
  }

  /// Avance del test en curso; null si el servicio no lo sabe dar (versión antigua).
  Future<SpeedProgress?> speedProgress() async {
    try {
      final r = await _call({'cmd': 'speed-progress'}, timeout: const Duration(seconds: 2));
      final p = r['progress'];
      return p is Map ? SpeedProgress.fromJson(Map<String, dynamic>.from(p)) : null;
    } on DaemonException {
      return null;
    }
  }

  Future<void> disconnect() => _call({'cmd': 'disconnect'}, timeout: const Duration(minutes: 2));

  Future<void> exclude(List<int> pids) => _call({'cmd': 'exclude', 'pids': pids});

  Future<void> include(List<int> pids) => _call({'cmd': 'include', 'pids': pids});

  Future<List<ExcludedProc>> excluded() async {
    final r = await _call({'cmd': 'excluded'});
    return [
      for (final p in (r['procs'] as List? ?? const []))
        ExcludedProc.fromJson(Map<String, dynamic>.from(p as Map)),
    ];
  }
}
