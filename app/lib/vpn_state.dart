import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import 'daemon_client.dart';
import 'desktop_apps.dart';
import 'i18n.dart';
import 'targets.dart';
import 'theme.dart';
import 'window_bar.dart';

/// Un túnel importado (fichero .conf guardado en el directorio de datos).
class TunnelFile {
  TunnelFile(this.file);
  final File file;
  String get name => p.basenameWithoutExtension(file.path);
}

/// Estado global de la app.
class AppState extends ChangeNotifier {
  AppState({required this.dataDir, DaemonClient? client}) : client = client ?? DaemonClient();

  final Directory dataDir;
  final DaemonClient client;

  Directory get tunnelsDir => Directory(p.join(dataDir.path, 'tuneles'));
  File get _settingsFile => File(p.join(dataDir.path, 'ajustes.json'));

  // Ajustes
  ThemeChoice theme = ThemeChoice.pizarra;
  Accent accent = accents.first;
  bool autoConnect = false;
  bool closeToBackground = true;
  String? selectedTunnel;

  /// Idioma elegido: 'es', 'en', 'auto' o el código de un `idiomas/<código>.conf` propio.
  String languageCode = CucuI18n.defaultCode;

  /// Ids de escritorio de las apps seleccionadas: fuera de la VPN en el modo
  /// «excluir», las únicas por la VPN en el modo «incluir».
  final Set<String> excludedApps = {};

  /// IPs, redes y dominios seleccionados (normalizados), con el mismo sentido.
  final List<String> excludedTargets = [];

  /// Direcciones de [excludedTargets] pausadas temporalmente (no se envían al
  /// servicio hasta reanudarlas).
  final Set<String> pausedTargets = {};

  /// Direcciones actualmente activas (las que se aplican en el servicio).
  List<String> get activeTargets => [
        for (final v in excludedTargets)
          if (!pausedTargets.contains(v)) v,
      ];

  bool isTargetPaused(String value) => pausedTargets.contains(value);

  List<TunnelFile> tunnels = [];
  VpnStatus status = const VpnStatus(state: VpnState.disconnected);
  bool busy = false;
  String? lastError;

  List<DesktopApp>? apps;
  bool loadingApps = false;

  // Test de velocidad
  bool speedRunning = false;
  String? speedPhase;
  SpeedResult? speedVpn;
  SpeedResult? speedDirect;
  String? speedError;
  DateTime? speedAt;

  /// Avance en vivo del test en curso (null con un servicio antiguo).
  SpeedProgress? speedLive;

  /// Velocidad momento a momento de la fase en curso (para la gráfica), por
  /// camino ('vpn' o 'direct') y fase ('download' o 'upload').
  final Map<String, List<double>> speedSamples = {};

  /// Mediciones anteriores, la más reciente primero.
  List<SpeedRecord> speedHistory = [];
  static const _historyMax = 30;
  File get _historyFile => File(p.join(dataDir.path, 'velocidad.json'));

  Timer? _poll;
  bool _autoConnectTried = false;
  bool _disposed = false;

  Future<void> init() async {
    await tunnelsDir.create(recursive: true);
    await _loadSettings();
    _loadSpeedHistory();
    await CucuI18n.instance.init(supportDir: dataDir, savedCode: languageCode);
    _updateTrayMenu();
    _loadTunnels();
    setCloseToBackground(closeToBackground);
    unawaited(loadApps());
    await refreshStatus();
    _poll = Timer.periodic(const Duration(seconds: 2), (_) => refreshStatus());
    // CUCU_SPEEDTEST: medir al abrir (capturas de pantalla).
    if (Platform.environment['CUCU_SPEEDTEST'] == '1') unawaited(runSpeedTest());
  }

  @override
  void dispose() {
    _disposed = true;
    _poll?.cancel();
    super.dispose();
  }

  // ---------- Ajustes ----------

  Future<void> _loadSettings() async {
    try {
      final j = jsonDecode(await _settingsFile.readAsString()) as Map<String, dynamic>;
      theme = ThemeChoice.parse(j['tema'] as String?);
      accent = accentById(j['acento'] as String?);
      autoConnect = j['autoconectar'] as bool? ?? false;
      closeToBackground = j['segundoPlano'] as bool? ?? true;
      selectedTunnel = j['tunel'] as String?;
      languageCode = (j['idioma'] as String?) ?? CucuI18n.defaultCode;
      excludedApps
        ..clear()
        ..addAll([for (final e in (j['excluidas'] as List? ?? const [])) '$e']);
      excludedTargets
        ..clear()
        ..addAll([for (final e in (j['direccionesExcluidas'] as List? ?? const [])) '$e']);
      final validTargets = excludedTargets.toSet();
      pausedTargets
        ..clear()
        ..addAll([
          for (final e in (j['direccionesPausadas'] as List? ?? const []))
            if (validTargets.contains('$e')) '$e',
        ]);
    } catch (_) {}
  }

  Future<void> _saveSettings() async {
    await _settingsFile.writeAsString(const JsonEncoder.withIndent('  ').convert({
      'tema': theme.name,
      'acento': accent.id,
      'autoconectar': autoConnect,
      'segundoPlano': closeToBackground,
      'tunel': selectedTunnel,
      'idioma': languageCode,
      'excluidas': excludedApps.toList()..sort(),
      'direccionesExcluidas': excludedTargets,
      'direccionesPausadas': pausedTargets.toList()..sort(),
    }));
  }

  void setTheme(ThemeChoice t) {
    theme = t;
    notifyListeners();
    _saveSettings();
  }

  void setAccent(Accent a) {
    accent = a;
    notifyListeners();
    _saveSettings();
  }

  /// Cambia el idioma de la interfaz al instante y lo guarda.
  void setLanguageCode(String code) {
    final clean = code.trim().toLowerCase();
    languageCode = clean.isEmpty ? CucuI18n.defaultCode : clean;
    CucuI18n.instance.setLanguage(languageCode);
    _updateTrayMenu();
    _updateTray();
    notifyListeners();
    _saveSettings();
  }

  void _updateTrayMenu() => setTrayMenuLabels(
        open: tr('tray.menu_open'),
        toggle: tr('tray.menu_toggle'),
        quit: tr('tray.menu_quit'),
      );

  void setAutoConnect(bool v) {
    autoConnect = v;
    notifyListeners();
    _saveSettings();
  }

  void setCloseToBackgroundPref(bool v) {
    closeToBackground = v;
    setCloseToBackground(v);
    notifyListeners();
    _saveSettings();
  }

  // ---------- Túneles ----------

  void _loadTunnels() {
    tunnels = tunnelsDir.listSync().whereType<File>().where((f) => f.path.endsWith('.conf')).map(TunnelFile.new).toList()
      ..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    if (selectedTunnel == null || !tunnels.any((t) => t.name == selectedTunnel)) {
      selectedTunnel = tunnels.isEmpty ? null : tunnels.first.name;
    }
  }

  void selectTunnel(String name) {
    selectedTunnel = name;
    notifyListeners();
    _saveSettings();
  }

  static String sanitizeTunnelName(String raw) {
    final s = raw.replaceAll(RegExp(r'[^A-Za-z0-9 _.\-áéíóúÁÉÍÓÚñÑüÜ]'), '_').trim();
    return s.isEmpty ? 'tunel' : (s.length > 48 ? s.substring(0, 48) : s);
  }

  /// Importa un .conf: lo valida con el servicio y lo guarda con permisos 600.
  /// Devuelve los avisos.
  Future<List<String>> importTunnel(String path, {String? name}) async {
    final text = await File(path).readAsString();
    final warnings = await client.validate(text);
    var base = sanitizeTunnelName(name ?? p.basenameWithoutExtension(path));
    var candidate = base;
    var n = 2;
    while (File(p.join(tunnelsDir.path, '$candidate.conf')).existsSync()) {
      candidate = '$base $n';
      n++;
    }
    final dest = File(p.join(tunnelsDir.path, '$candidate.conf'));
    await dest.writeAsString(text);
    await Process.run('chmod', ['600', dest.path]);
    _loadTunnels();
    selectedTunnel ??= candidate;
    if (tunnels.length == 1) selectedTunnel = candidate;
    notifyListeners();
    await _saveSettings();
    return warnings;
  }

  Future<void> deleteTunnel(TunnelFile t) async {
    if (status.state == VpnState.connected && status.tunnel == t.name) await disconnect();
    await t.file.delete();
    _loadTunnels();
    notifyListeners();
    await _saveSettings();
  }

  Future<void> renameTunnel(TunnelFile t, String newName) async {
    final clean = sanitizeTunnelName(newName);
    final dest = File(p.join(tunnelsDir.path, '$clean.conf'));
    if (dest.existsSync()) throw Exception(tr('tunnels.exists', {'name': clean}));
    await t.file.rename(dest.path);
    if (selectedTunnel == t.name) selectedTunnel = clean;
    _loadTunnels();
    notifyListeners();
    await _saveSettings();
  }

  /// Resumen no secreto de un túnel (para la ficha): sin claves privadas.
  Map<String, String> tunnelSummary(TunnelFile t) {
    final out = <String, String>{};
    try {
      String section = '';
      for (final raw in t.file.readAsLinesSync()) {
        final line = raw.split('#').first.trim();
        if (line.startsWith('[')) {
          section = line.toLowerCase();
          continue;
        }
        final i = line.indexOf('=');
        if (i < 0) continue;
        final k = line.substring(0, i).trim().toLowerCase();
        final v = line.substring(i + 1).trim();
        if (section == '[interface]' && (k == 'address' || k == 'dns' || k == 'mtu')) {
          out[k] = out.containsKey(k) ? '${out[k]}, $v' : v;
        } else if (section == '[peer]' && (k == 'endpoint' || k == 'allowedips')) {
          out[k] = out.containsKey(k) ? '${out[k]}, $v' : v;
        }
      }
    } catch (_) {}
    return out;
  }

  // ---------- Ofuscación ----------

  /// Línea de comentario del .conf con la URL de ofuscación (ver
  /// daemon/internal/wgconf/obfs.go). Es un comentario: el fichero sigue
  /// valiendo para otros clientes WireGuard.
  static const obfuscationKey = 'CucuVPN-Obfuscation';
  static final _obfsLine = RegExp(r'^\s*#\s*' + obfuscationKey + r'\s*=\s*(.*?)\s*$', caseSensitive: false);

  /// URL de ofuscación de un túnel (con su clave secreta), o null.
  String? tunnelObfuscation(TunnelFile t) {
    try {
      for (final line in t.file.readAsLinesSync()) {
        final m = _obfsLine.firstMatch(line);
        if (m != null) return m.group(1);
      }
    } catch (_) {}
    return null;
  }

  /// Servidor de la URL de ofuscación, sin la clave (para mostrar).
  static String obfuscationServer(String url) {
    final u = Uri.tryParse(url);
    return u == null || u.host.isEmpty ? url : (u.hasPort ? '${u.host}:${u.port}' : u.host);
  }

  /// Pone o quita (url null o vacía) la ofuscación de un túnel. El servicio
  /// valida el resultado antes de guardarlo. Si el túnel está conectado, hay
  /// que reconectar para aplicarlo (devuelve true en ese caso).
  Future<bool> setTunnelObfuscation(TunnelFile t, String? url) async {
    final lines = (await t.file.readAsLines()).where((l) => !_obfsLine.hasMatch(l)).toList();
    final clean = url?.trim() ?? '';
    if (clean.isNotEmpty) {
      // Al principio de [Interface] (o del fichero), donde se ve al abrirlo.
      final i = lines.indexWhere((l) => l.trim().toLowerCase() == '[interface]');
      lines.insert(i + 1, '# $obfuscationKey = $clean');
    }
    final text = '${lines.join('\n')}\n';
    await client.validate(text);
    await t.file.writeAsString(text);
    await Process.run('chmod', ['600', t.file.path]);
    notifyListeners();
    return status.state == VpnState.connected && status.tunnel == t.name;
  }

  // ---------- Conexión ----------

  Future<void> refreshStatus() async {
    final s = await client.status();
    if (busy || _disposed) return; // durante conectar/desconectar manda la operación en curso
    status = s;
    _updateTray();
    notifyListeners();
    // Conexión automática: una sola vez, en cuanto el servicio responda.
    if (!_autoConnectTried && s.state != VpnState.unavailable) {
      _autoConnectTried = true;
      if (autoConnect && s.state == VpnState.disconnected && selectedTunnel != null) {
        unawaited(connect());
      }
    }
  }

  void _updateTray() {
    final (st, tip) = switch (status.state) {
      VpnState.connected => (TrayStatus.ok, tr('tray.connected', {'tunnel': status.tunnel ?? ''})),
      VpnState.connecting => (TrayStatus.syncing, tr('tray.connecting')),
      VpnState.error => (TrayStatus.error, tr('tray.error')),
      VpnState.blocked => (TrayStatus.error, tr('tray.blocked')),
      VpnState.unavailable => (TrayStatus.error, tr('tray.unavailable')),
      VpnState.disconnected => (TrayStatus.paused, tr('tray.disconnected')),
    };
    updateSystemTray(status: st, tooltip: tip);
  }

  Future<void> connect() async {
    final name = selectedTunnel;
    if (name == null || busy) return;
    final t = tunnels.where((t) => t.name == name).firstOrNull;
    if (t == null) return;
    busy = true;
    lastError = null;
    status = VpnStatus(
        state: VpnState.connecting,
        tunnel: name,
        splitMode: status.splitMode,
        excludedCount: status.excludedCount,
        options: status.options);
    _updateTray();
    notifyListeners();
    try {
      status = await client.connect(
        name,
        await t.file.readAsString(),
        activeTargets,
        apps: apps != null ? selectedAppRules : null,
      );
    } catch (e) {
      lastError = '$e';
      busy = false;
      await refreshStatus();
    } finally {
      busy = false;
      _updateTray();
      notifyListeners();
    }
  }

  Future<void> disconnect() async {
    if (busy) return;
    busy = true;
    lastError = null;
    notifyListeners();
    try {
      await client.disconnect();
    } catch (e) {
      lastError = '$e';
    } finally {
      busy = false;
      await refreshStatus();
    }
  }

  Future<void> toggle() => switch (status.state) {
        VpnState.connected || VpnState.error || VpnState.blocked => disconnect(),
        _ => connect(),
      };

  // ---------- Opciones de red ----------

  VpnOptions get options => status.options;
  bool get includeMode => status.options.includeMode;

  /// Cambia kill switch, red local o modo en el servicio.
  Future<void> setOptions({bool? killSwitch, bool? allowLan, String? mode}) async {
    final o = status.options.copyWith(killSwitch: killSwitch, allowLan: allowLan, mode: mode);
    try {
      status = await client.setOptions(o);
      lastError = null;
    } catch (e) {
      lastError = tr('settings.option_failed', {'error': e});
    }
    _updateTray();
    notifyListeners();
  }

  // ---------- Test de velocidad ----------

  /// Mide por la VPN (si está conectada) y por la conexión normal.
  Future<void> runSpeedTest() async {
    if (speedRunning) return;
    speedRunning = true;
    speedError = null;
    speedVpn = null;
    speedDirect = null;
    speedLive = null;
    speedSamples.clear();
    notifyListeners();
    final tunnel = status.state == VpnState.connected ? status.tunnel : null;
    final poll = Timer.periodic(const Duration(milliseconds: 250), (_) => _pollSpeed());
    try {
      if (tunnel != null) {
        speedPhase = tr('speed.phase_vpn');
        notifyListeners();
        speedVpn = await client.speedTest('vpn');
      }
      speedPhase = tr('speed.phase_direct');
      notifyListeners();
      speedDirect = await client.speedTest('direct');
      speedAt = DateTime.now();
      _addSpeedRecord(SpeedRecord(at: speedAt!, tunnel: tunnel, vpn: speedVpn, direct: speedDirect));
    } catch (e) {
      speedError = '$e';
    } finally {
      poll.cancel();
      speedRunning = false;
      speedPhase = null;
      speedLive = null;
      notifyListeners();
    }
  }

  bool _polling = false;

  Future<void> _pollSpeed() async {
    if (_polling || !speedRunning) return;
    _polling = true;
    try {
      final pr = await client.speedProgress();
      if (pr == null || !speedRunning) return;
      speedLive = pr;
      if (pr.running && (pr.phase == 'download' || pr.phase == 'upload')) {
        speedSamples.putIfAbsent('${pr.path}.${pr.phase}', () => []).add(pr.mbps);
      }
      notifyListeners();
    } finally {
      _polling = false;
    }
  }

  void _loadSpeedHistory() {
    try {
      final list = jsonDecode(_historyFile.readAsStringSync()) as List;
      speedHistory = [for (final e in list) SpeedRecord.fromJson(Map<String, dynamic>.from(e as Map))];
    } catch (_) {
      speedHistory = [];
    }
  }

  void _addSpeedRecord(SpeedRecord r) {
    speedHistory = [r, ...speedHistory].take(_historyMax).toList();
    _saveSpeedHistory();
  }

  void clearSpeedHistory() {
    speedHistory = [];
    notifyListeners();
    _saveSpeedHistory();
  }

  void _saveSpeedHistory() {
    try {
      _historyFile.writeAsStringSync(jsonEncode([for (final r in speedHistory) r.toJson()]));
    } catch (_) {}
  }

  // ---------- Apps excluidas ----------

  /// Reglas serializadas de las apps seleccionadas para el servicio.
  List<Map<String, Object?>> get selectedAppRules => [
        for (final a in apps ?? const <DesktopApp>[])
          if (excludedApps.contains(a.id)) a.toRuleJson(),
      ];

  Future<void> loadApps({bool force = false}) async {
    if (loadingApps || (apps != null && !force)) return;
    loadingApps = true;
    if (!_disposed) notifyListeners();
    try {
      apps = await scanDesktopApps();
      if (_disposed) return;
      final installedIds = <String>{};
      var dirty = false;
      // Migración: conserva cualquier app que estuviera marcada mediante .desktop
      // de versiones anteriores antes de limpiar esos ficheros.
      for (final a in apps!) {
        installedIds.add(a.id);
        if (isOverridden(a)) {
          if (excludedApps.add(a.id)) dirty = true;
        }
      }
      // Quita de la lista las apps que ya se desinstalaron.
      final stale = excludedApps.where((id) => !installedIds.contains(id)).toList();
      if (stale.isNotEmpty) {
        excludedApps.removeAll(stale);
        dirty = true;
      }
      // Elimina los .desktop que hubieran dejado versiones anteriores (ahora el
      // servicio vigila los procesos desde el kernel sin tocar la barra lateral).
      await removeAllLegacyOverrides();
      if (dirty && !_disposed) await _saveSettings();
      if (!_disposed && status.state != VpnState.unavailable) {
        try {
          await client.setApps(selectedAppRules);
        } catch (_) {}
      }
    } finally {
      loadingApps = false;
      if (!_disposed) notifyListeners();
    }
  }

  bool isExcluded(DesktopApp a) => excludedApps.contains(a.id);

  // ---------- Direcciones excluidas ----------

  /// Añade una IP, red o dominio. Devuelve la entrada normalizada, o lanza un
  /// error si no es válida o ya estaba.
  Future<ExcludedTarget> addTarget(String raw) async {
    final t = ExcludedTarget.parse(raw);
    if (t == null) {
      throw Exception(tr('targets.invalid', {'value': raw.trim()}));
    }
    if (excludedTargets.contains(t.value)) {
      throw Exception(tr('targets.duplicate', {'value': t.value}));
    }
    excludedTargets.add(t.value);
    await _pushTargets();
    return t;
  }

  Future<void> removeTarget(String value) async {
    excludedTargets.remove(value);
    pausedTargets.remove(value);
    await _pushTargets();
  }

  /// Pausa o reanuda temporalmente una dirección sin quitarla de la lista.
  Future<void> setTargetPaused(String value, bool paused) async {
    if (!excludedTargets.contains(value)) return;
    final changed = paused ? pausedTargets.add(value) : pausedTargets.remove(value);
    if (!changed) return;
    await _pushTargets();
  }

  Future<void> _pushTargets() async {
    notifyListeners();
    await _saveSettings();
    if (status.state == VpnState.unavailable) return; // se enviará al conectar
    try {
      final warns = await client.setTargets(activeTargets);
      if (warns.isNotEmpty) lastError = warns.join(' · ');
    } catch (e) {
      lastError = tr('targets.apply_failed', {'error': e});
    }
    unawaited(refreshStatus());
    notifyListeners();
  }

  /// Marca o desmarca una app. Devuelve cuántos procesos abiertos se movieron.
  /// No toca ficheros .desktop: envía la lista al servicio, que vigila los
  /// procesos nuevos desde el kernel y aplica el cambio al vuelo.
  Future<int> setExcluded(DesktopApp a, bool excluded, {bool applyToRunning = true}) async {
    if (excluded) {
      excludedApps.add(a.id);
    } else {
      excludedApps.remove(a.id);
    }
    notifyListeners();
    await _saveSettings();
    if (!applyToRunning) return 0;
    try {
      final moved = await client.setApps(selectedAppRules);
      unawaited(refreshStatus());
      return moved;
    } catch (_) {
      // Respaldo con servicios anteriores que no tengan `set-apps`.
      final pids = findRunningPids(a);
      if (pids.isEmpty) return 0;
      try {
        if (excluded) {
          await client.exclude(pids);
        } else {
          await client.include(pids);
        }
      } catch (e) {
        lastError = '$e';
        notifyListeners();
        return 0;
      }
      unawaited(refreshStatus());
      return pids.length;
    }
  }

  /// Saca de la VPN los procesos que ya estén abiertos de una app excluida.
  /// Devuelve cuántos se movieron.
  Future<int> applyToRunning(DesktopApp a) async {
    final pids = findRunningPids(a);
    if (pids.isEmpty) return 0;
    await client.exclude(pids);
    unawaited(refreshStatus());
    return pids.length;
  }

  Future<void> launchWithoutVpn(DesktopApp a) => launchExcluded(a);
}

/// Una medición del test de velocidad (por la VPN, si estaba conectada, y sin ella).
class SpeedRecord {
  const SpeedRecord({required this.at, this.tunnel, this.vpn, this.direct});

  factory SpeedRecord.fromJson(Map<String, dynamic> j) {
    SpeedResult? res(Object? v) => v is Map ? SpeedResult.fromJson(Map<String, dynamic>.from(v)) : null;
    return SpeedRecord(
      at: DateTime.fromMillisecondsSinceEpoch((j['fecha'] as num? ?? 0).toInt()),
      tunnel: j['tunel'] as String?,
      vpn: res(j['vpn']),
      direct: res(j['sinVpn']),
    );
  }

  final DateTime at;
  final String? tunnel;
  final SpeedResult? vpn;
  final SpeedResult? direct;

  Map<String, Object?> toJson() => {
        'fecha': at.millisecondsSinceEpoch,
        'tunel': tunnel,
        'vpn': vpn?.toJson(),
        'sinVpn': direct?.toJson(),
      };
}
