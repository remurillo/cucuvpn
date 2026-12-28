import 'dart:io';

import 'package:path/path.dart' as p;

/// Lanzador que saca un programa de la VPN (instalado por el paquete).
const excludeLauncher = '/usr/bin/cucu-vpn-exclude';

/// Marca que identifica los .desktop que escribe CucuVPN.
const _ownMarker = 'X-CucuVPN-Excluded=true';
const _backupSuffix = '.cucuvpn-copia';

/// Una aplicación instalada (fichero .desktop).
class DesktopApp {
  DesktopApp({
    required this.id,
    required this.name,
    required this.exec,
    required this.sourcePath,
    this.comment = '',
    this.iconPath,
    this.flatpak = false,
    this.snap = false,
  });

  /// Identificador de escritorio, p. ej. «firefox_firefox.desktop».
  final String id;
  final String name;
  final String comment;
  final String exec;

  /// Fichero .desktop original del sistema (no el de CucuVPN).
  final String sourcePath;
  final String? iconPath;
  final bool flatpak;
  final bool snap;

  /// Nombre del ejecutable, para buscar la app si ya está abierta.
  String get binaryName {
    final path = _binaryArg;
    if (path == null) return '';
    final args = execArgs(exec);
    final i = args.indexOf(path);
    if (p.basename(path) == 'flatpak') {
      // flatpak run [opciones] org.app.Id
      final rest = args.skip(i + 2).where((a) => !a.startsWith('-')).toList();
      return rest.isNotEmpty ? rest.first : 'flatpak';
    }
    return p.basename(path);
  }

  /// Ruta completa del ejecutable (buscándolo en PATH si hace falta).
  String? get binaryPath {
    final arg = _binaryArg;
    if (arg == null) return null;
    if (arg.startsWith('/')) return arg;
    for (final dir in (Platform.environment['PATH'] ?? '/usr/bin:/bin').split(':')) {
      final f = p.join(dir, arg);
      if (File(f).existsSync()) return f;
    }
    return null;
  }

  /// Regla serializable para enviar al servicio (`set-apps`), que vigila los
  /// procesos nuevos desde el kernel sin tocar ficheros .desktop.
  Map<String, Object?> toRuleJson({List<String>? dataDirs}) {
    final m = ProcessMatcher.forApp(this, dataDirs: dataDirs);
    return {
      'id': id,
      'scopeNames': m.scopeNames.toList()..sort(),
      if (m.binaryName.isNotEmpty) 'binaryName': m.binaryName,
      if (m.programDir != null) 'programDir': m.programDir,
      if (m.flatpakId != null) 'flatpakId': m.flatpakId,
    };
  }

  String? get _binaryArg {
    final args = execArgs(exec);
    var i = 0;
    if (args.isNotEmpty && p.basename(args.first) == 'env') {
      i = 1;
      while (i < args.length && args[i].contains('=')) {
        i++;
      }
    }
    return i < args.length ? args[i] : null;
  }
}

List<String> _dataDirs() {
  final home = Platform.environment['HOME'] ?? '';
  final dataHome = Platform.environment['XDG_DATA_HOME'] ?? p.join(home, '.local', 'share');
  final dirs = (Platform.environment['XDG_DATA_DIRS'] ?? '/usr/local/share:/usr/share')
      .split(':')
      .where((d) => d.isNotEmpty)
      .toList();
  for (final extra in [
    '/var/lib/flatpak/exports/share',
    p.join(dataHome, 'flatpak', 'exports', 'share'),
    '/var/lib/snapd/desktop',
  ]) {
    if (!dirs.contains(extra)) dirs.add(extra);
  }
  return [dataHome, ...dirs];
}

String userApplicationsDir() {
  final home = Platform.environment['HOME'] ?? '';
  final dataHome = Platform.environment['XDG_DATA_HOME'] ?? p.join(home, '.local', 'share');
  return p.join(dataHome, 'applications');
}

/// Lee un .desktop y devuelve las claves de [Desktop Entry].
Map<String, String> parseDesktopEntry(String text) {
  final out = <String, String>{};
  var inMain = false;
  for (final raw in text.split('\n')) {
    final line = raw.trim();
    if (line.startsWith('[')) {
      inMain = line == '[Desktop Entry]';
      continue;
    }
    if (!inMain || line.isEmpty || line.startsWith('#')) continue;
    final i = line.indexOf('=');
    if (i <= 0) continue;
    out.putIfAbsent(line.substring(0, i).trim(), () => line.substring(i + 1).trim());
  }
  return out;
}

String _localized(Map<String, String> e, String key) {
  final lang = (Platform.environment['LANG'] ?? 'es').split('.').first;
  final short = lang.split('_').first;
  return e['$key[$lang]'] ?? e['$key[$short]'] ?? e[key] ?? '';
}

/// Divide una línea Exec según la especificación de escritorio y quita los
/// códigos de campo (%u, %F...).
List<String> execArgs(String exec) {
  final args = <String>[];
  final cur = StringBuffer();
  var quoted = false;
  var has = false;
  for (var i = 0; i < exec.length; i++) {
    final c = exec[i];
    if (quoted) {
      if (c == '\\' && i + 1 < exec.length) {
        cur.write(exec[++i]);
      } else if (c == '"') {
        quoted = false;
      } else {
        cur.write(c);
      }
    } else if (c == '"') {
      quoted = true;
      has = true;
    } else if (c == ' ' || c == '\t') {
      if (has || cur.isNotEmpty) args.add(cur.toString());
      cur.clear();
      has = false;
    } else {
      cur.write(c);
    }
  }
  if (has || cur.isNotEmpty) args.add(cur.toString());
  return [
    for (final a in args)
      if (!RegExp(r'^%[fFuUdDnNickvm]$').hasMatch(a)) a.replaceAll('%%', '%'),
  ];
}

/// Busca las aplicaciones visibles del sistema.
Future<List<DesktopApp>> scanDesktopApps() async {
  final found = <String, DesktopApp>{};
  final userDir = userApplicationsDir();
  for (final base in _dataDirs()) {
    final dir = Directory(p.join(base, 'applications'));
    if (!dir.existsSync()) continue;
    for (final f in dir.listSync().whereType<File>()) {
      if (!f.path.endsWith('.desktop')) continue;
      final id = p.basename(f.path);
      if (found.containsKey(id)) continue;
      String text;
      try {
        text = f.readAsStringSync();
      } catch (_) {
        continue;
      }
      var source = f.path;
      // Si es una copia de CucuVPN, la app real es la del sistema (o la copia de seguridad).
      if (p.dirname(f.path) == userDir && text.contains(_ownMarker)) {
        final backup = File('${f.path}$_backupSuffix');
        final original = backup.existsSync() ? backup.path : _systemDesktopFile(id, userDir);
        if (original == null) continue;
        source = original;
        text = File(original).readAsStringSync();
      }
      final e = parseDesktopEntry(text);
      if (e['Type'] != 'Application' || e['NoDisplay'] == 'true' || e['Hidden'] == 'true') continue;
      final exec = e['Exec'] ?? '';
      if (exec.isEmpty) continue;
      final name = _localized(e, 'Name');
      if (name.isEmpty) continue;
      found[id] = DesktopApp(
        id: id,
        name: name,
        comment: _localized(e, 'Comment'),
        exec: exec,
        sourcePath: source,
        iconPath: resolveIcon(e['Icon']),
        flatpak: source.contains('/flatpak/'),
        snap: source.contains('/snapd/') || exec.contains('/snap/bin/'),
      );
    }
  }
  final apps = found.values.toList()..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
  return apps;
}

/// Elimina todas las copias .desktop creadas anteriormente por CucuVPN en
/// ~/.local/share/applications/ (restaurando la copia de seguridad si existía),
/// ya que ahora el servicio vigila los procesos nuevos desde el kernel sin
/// tocar ficheros .desktop (evitando que GNOME/ubuntu-dock pierda los iconos).
Future<List<String>> removeAllLegacyOverrides({String? userDir}) async {
  final dirPath = userDir ?? userApplicationsDir();
  final dir = Directory(dirPath);
  if (!dir.existsSync()) return const [];
  final removed = <String>[];
  for (final f in dir.listSync().whereType<File>()) {
    final id = p.basename(f.path);
    if (!id.endsWith('.desktop')) continue;
    try {
      final text = await f.readAsString();
      if (!text.contains(_ownMarker)) continue;
      final backup = File('${f.path}$_backupSuffix');
      if (backup.existsSync()) {
        await backup.rename(f.path);
      } else {
        await f.delete();
      }
      removed.add(id);
    } catch (_) {}
  }
  if (removed.isNotEmpty && userDir == null) {
    await _refreshDesktopDb(dirPath);
  }
  return removed;
}

/// Elimina copias de CucuVPN en ~/.local/share/applications cuyos programas ya
/// no están instalados (ni tienen copia de seguridad propia ni fichero original
/// del sistema). Devuelve los nombres de los ficheros borrados.
Future<List<String>> cleanOrphanedOverrides({String? userDir, List<String>? dataDirs}) async {
  final dirPath = userDir ?? userApplicationsDir();
  final dir = Directory(dirPath);
  if (!dir.existsSync()) return const [];
  final removed = <String>[];
  for (final f in dir.listSync().whereType<File>()) {
    final id = p.basename(f.path);
    if (!id.endsWith('.desktop')) continue;
    try {
      final text = await f.readAsString();
      if (!text.contains(_ownMarker)) continue;
      if (File('${f.path}$_backupSuffix').existsSync()) continue;
      if (_systemDesktopFile(id, dirPath, dataDirs: dataDirs) != null) continue;
      await f.delete();
      removed.add(id);
    } catch (_) {}
  }
  if (removed.isNotEmpty && userDir == null) {
    await _refreshDesktopDb(dirPath);
  }
  return removed;
}

String? _systemDesktopFile(String id, String userDir, {List<String>? dataDirs}) {
  for (final base in dataDirs ?? _dataDirs()) {
    final path = p.join(base, 'applications', id);
    if (p.normalize(p.dirname(path)) == p.normalize(userDir)) continue;
    if (File(path).existsSync()) return path;
  }
  return null;
}

final _iconCache = <String, String?>{};

/// Busca un icono PNG (Flutter no pinta SVG sin paquetes extra).
String? resolveIcon(String? icon) {
  if (icon == null || icon.isEmpty) return null;
  if (icon.startsWith('/')) return icon.endsWith('.png') && File(icon).existsSync() ? icon : null;
  return _iconCache.putIfAbsent(icon, () {
    final bases = [
      ..._dataDirs().map((d) => p.join(d, 'icons')),
      p.join(Platform.environment['HOME'] ?? '', '.icons'),
    ];
    for (final size in ['64x64', '48x48', '128x128', '96x96', '256x256', '32x32', '512x512']) {
      for (final b in bases) {
        for (final theme in ['hicolor', 'Yaru', 'Adwaita']) {
          final f = p.join(b, theme, size, 'apps', '$icon.png');
          if (File(f).existsSync()) return f;
        }
      }
    }
    final px = '/usr/share/pixmaps/$icon.png';
    return File(px).existsSync() ? px : null;
  });
}

/// ¿Está la app marcada como excluida (tiene la copia de CucuVPN)?
bool isOverridden(DesktopApp app) {
  final f = File(p.join(userApplicationsDir(), app.id));
  return f.existsSync() && f.readAsStringSync().contains(_ownMarker);
}

/// Escribe en ~/.local/share/applications una copia del .desktop cuyas líneas
/// Exec pasan por cucu-vpn-exclude. Así la app se abre fuera de la VPN también
/// desde el menú, el dock o el navegador de archivos. Lo mismo con sus accesos
/// ocultos (ver [aliasDesktopFiles]), para que el escritorio no la lance por
/// ellos dentro de la VPN ni le asigne sus ventanas a otro icono.
Future<void> writeOverride(DesktopApp app) async {
  final dir = Directory(userApplicationsDir());
  await dir.create(recursive: true);
  var changed = await _writeOne(dir.path, app.id, app.sourcePath);
  for (final alias in aliasDesktopFiles(app)) {
    if (await _writeOne(dir.path, p.basename(alias), alias)) changed = true;
  }
  if (changed) await _refreshDesktopDb(dir.path);
}

Future<bool> _writeOne(String dir, String id, String sourcePath) async {
  final target = File(p.join(dir, id));
  if (target.existsSync()) {
    final current = await target.readAsString();
    if (current.contains(_ownMarker)) return false;
    // El usuario ya tenía su propia versión: se guarda para restaurarla.
    await target.copy('${target.path}$_backupSuffix');
  }
  final source = await File(sourcePath).readAsString();
  // Escritura atómica (fichero temporal sin sufijo .desktop + rename): así
  // GNOME Shell / ubuntu-dock nunca leen un .desktop de 0 bytes al vuelo y no
  // pierden el icono ni las ventanas abiertas de la barra lateral.
  final tmp = File(p.join(dir, '.$id.cucuvpn-tmp'));
  try {
    await tmp.writeAsString(buildOverride(source), flush: true);
    await tmp.rename(target.path);
  } catch (_) {
    if (tmp.existsSync()) await tmp.delete();
    rethrow;
  }
  return true;
}

/// Accesos ocultos (NoDisplay) de la misma app: mismo programa y misma
/// StartupWMClass. Chrome, por ejemplo, trae «google-chrome.desktop» (el del
/// menú y el dock) y «com.google.Chrome.desktop» (oculto, el que usan el portal
/// de escritorio y los enlaces abiertos desde otras apps).
List<String> aliasDesktopFiles(DesktopApp app, {List<String>? dataDirs}) {
  final Map<String, String> main;
  try {
    main = parseDesktopEntry(File(app.sourcePath).readAsStringSync());
  } catch (_) {
    return const [];
  }
  final wmClass = main['StartupWMClass'] ?? '';
  final binary = app.binaryName;
  if (wmClass.isEmpty || binary.isEmpty) return const [];
  final userDir = userApplicationsDir();
  final seen = <String>{app.id};
  final out = <String>[];
  for (final base in dataDirs ?? _dataDirs()) {
    final dir = Directory(p.join(base, 'applications'));
    if (p.normalize(dir.path) == p.normalize(userDir) || !dir.existsSync()) continue;
    for (final f in dir.listSync().whereType<File>()) {
      final id = p.basename(f.path);
      if (!id.endsWith('.desktop') || !seen.add(id)) continue;
      try {
        final e = parseDesktopEntry(f.readAsStringSync());
        if (e['NoDisplay'] != 'true' || e['StartupWMClass'] != wmClass) continue;
        final alias = DesktopApp(id: id, name: '', exec: e['Exec'] ?? '', sourcePath: f.path);
        if (alias.binaryName == binary) out.add(f.path);
      } catch (_) {}
    }
  }
  return out;
}

/// Genera el contenido del .desktop modificado.
String buildOverride(String source) {
  final out = StringBuffer();
  var inMain = false;
  var markerWritten = false;
  for (final line in source.split('\n')) {
    final t = line.trimLeft();
    if (t.startsWith('[')) {
      if (inMain && !markerWritten) {
        out.writeln(_ownMarker);
        markerWritten = true;
      }
      inMain = t.trim() == '[Desktop Entry]';
    }
    if (t.startsWith('Exec=') && !t.contains(excludeLauncher)) {
      out.writeln('Exec=$excludeLauncher ${t.substring(5)}');
    } else if (t.startsWith('TryExec=') || t.startsWith('DBusActivatable=')) {
      // TryExec no cambia; DBusActivatable haría que se ignorase Exec.
      if (t.startsWith('TryExec=')) out.writeln(line);
    } else {
      out.writeln(line);
    }
  }
  if (!markerWritten) out.writeln(_ownMarker);
  return out.toString().replaceAll(RegExp(r'\n+$'), '\n');
}

/// Quita la copia de CucuVPN (y las de sus accesos ocultos) y restaura la del
/// usuario si la había.
Future<void> removeOverride(DesktopApp app) async {
  final dir = userApplicationsDir();
  var changed = false;
  for (final id in {app.id, for (final a in aliasDesktopFiles(app)) p.basename(a)}) {
    final target = File(p.join(dir, id));
    final backup = File('${target.path}$_backupSuffix');
    if (backup.existsSync()) {
      // Rename atómico sobre el destino: evita un instante sin fichero .desktop.
      await backup.rename(target.path);
      changed = true;
    } else if (target.existsSync() && (await target.readAsString()).contains(_ownMarker)) {
      await target.delete();
      changed = true;
    }
  }
  if (changed) await _refreshDesktopDb(dir);
}

Future<void> _refreshDesktopDb(String dir) async {
  try {
    await Process.run('update-desktop-database', [dir]);
  } catch (_) {}
}

/// Abre la app fuera de la VPN.
Future<void> launchExcluded(DesktopApp app) async {
  final args = execArgs(app.exec);
  if (args.isEmpty) return;
  await Process.start(excludeLauncher, args, mode: ProcessStartMode.detached);
}

/// Procesos del usuario que pertenecen a la app. Se reconocen de tres formas:
///  1. por el scope de systemd en el que el escritorio lanza cada app
///     (p. ej. «app-gnome-google\x2dchrome-38085.scope», «snap.firefox.firefox-….scope»,
///     «app-flatpak-org.gimp.GIMP-….scope»), que incluye a todos sus procesos hijos;
///  2. por la carpeta real del programa, cuando el Exec es un enlace o un guion
///     (/usr/bin/google-chrome-stable → /opt/google/chrome/, donde vive «chrome»);
///  3. por el nombre del ejecutable.
List<int> findRunningPids(DesktopApp app) {
  final matcher = ProcessMatcher.forApp(app);
  final uid = _myUid();
  final pids = <int>[];
  for (final d in Directory('/proc').listSync().whereType<Directory>()) {
    final pid = int.tryParse(p.basename(d.path));
    if (pid == null || pid == pid0) continue;
    try {
      if (uid != null && _procUid(pid) != uid) continue;
      String exe = '';
      try {
        exe = Link('${d.path}/exe').resolveSymbolicLinksSync();
      } catch (_) {}
      final proc = ProcInfo(
        comm: File('${d.path}/comm').readAsStringSync().trim(),
        exe: exe,
        cgroup: File('${d.path}/cgroup').readAsStringSync(),
        cmdline: app.flatpak ? File('${d.path}/cmdline').readAsStringSync() : '',
      );
      if (matcher.matches(proc)) pids.add(pid);
    } catch (_) {}
  }
  return pids;
}

/// Lo que se lee de `/proc/<pid>` para reconocer un proceso.
class ProcInfo {
  const ProcInfo({required this.comm, required this.exe, required this.cgroup, this.cmdline = ''});
  final String comm;
  final String exe;
  final String cgroup;
  final String cmdline;
}

/// Reglas para saber si un proceso es de una app.
class ProcessMatcher {
  ProcessMatcher({required this.scopeNames, required this.binaryName, this.programDir, this.flatpakId});

  factory ProcessMatcher.forApp(DesktopApp app, {List<String>? dataDirs}) {
    final base = app.id.endsWith('.desktop') ? app.id.substring(0, app.id.length - 8) : app.id;
    final scopes = <String>{'app-gnome-$base-', 'app-$base-', 'app-flatpak-$base-'};
    for (final alias in aliasDesktopFiles(app, dataDirs: dataDirs)) {
      final aBase = p.basenameWithoutExtension(alias);
      scopes.addAll(['app-gnome-$aBase-', 'app-$aBase-']);
    }
    if (app.snap) {
      // firefox_firefox.desktop → snap.firefox.firefox-<uuid>.scope
      scopes.add('snap.${base.replaceAll('_', '.')}');
      scopes.add('snap.${base.split('_').first}.');
    }
    final name = app.binaryName;
    if (app.flatpak && name.isNotEmpty) scopes.add('app-flatpak-$name-');
    return ProcessMatcher(
      scopeNames: scopes,
      binaryName: name,
      programDir: _programDir(app),
      flatpakId: app.flatpak ? name : null,
    );
  }

  final Set<String> scopeNames;
  final String binaryName;

  /// Carpeta propia del programa (nunca /usr/bin y similares).
  final String? programDir;
  final String? flatpakId;

  bool matches(ProcInfo proc) {
    final cg = unescapeSystemd(proc.cgroup);
    for (final line in cg.split('\n')) {
      if (!line.startsWith('0::')) continue;
      final unit = line.split('/').last;
      for (final s in scopeNames) {
        if (unit.startsWith(s)) return true;
      }
    }
    if (programDir != null && proc.exe.isNotEmpty && p.isWithin(programDir!, proc.exe)) return true;
    if (binaryName.isNotEmpty) {
      final short = binaryName.length > 15 ? binaryName.substring(0, 15) : binaryName;
      if (proc.comm == short || p.basename(proc.exe) == binaryName) return true;
    }
    if (flatpakId != null && proc.cmdline.contains(flatpakId!)) return true;
    return false;
  }
}

/// Deshace los escapes de systemd («google\x2dchrome» → «google-chrome»).
String unescapeSystemd(String s) => s.replaceAllMapped(
      RegExp(r'\\x([0-9a-fA-F]{2})'),
      (m) => String.fromCharCode(int.parse(m[1]!, radix: 16)),
    );

const _genericBinDirs = {'/usr/bin', '/bin', '/usr/sbin', '/sbin', '/usr/local/bin', '/usr/games', '/snap/bin'};

String? _programDir(DesktopApp app) {
  if (app.flatpak || app.snap) return null;
  final path = app.binaryPath;
  if (path == null) return null;
  try {
    final real = File(path).resolveSymbolicLinksSync();
    final dir = p.dirname(real);
    if (_genericBinDirs.contains(dir) || dir == '/usr/lib' || dir == '/opt') return null;
    return dir;
  } catch (_) {
    return null;
  }
}

/// PID de este proceso (para no incluirse).
final pid0 = pid;

int? _myUid() {
  try {
    return _procUid(pid);
  } catch (_) {
    return null;
  }
}

int? _procUid(int pid) {
  for (final line in File('/proc/$pid/status').readAsLinesSync()) {
    if (line.startsWith('Uid:')) return int.tryParse(line.split(RegExp(r'\s+'))[1]);
  }
  return null;
}
