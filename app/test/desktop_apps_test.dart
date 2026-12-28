import 'dart:io';

import 'package:cucu_vpn/desktop_apps.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('execArgs quita códigos de campo y respeta comillas', () {
    expect(execArgs('env BAMF=1 /snap/bin/firefox %u'), ['env', 'BAMF=1', '/snap/bin/firefox']);
    expect(execArgs('"/opt/Mi App/app" --x "a b" %F'), ['/opt/Mi App/app', '--x', 'a b']);
    expect(execArgs('/usr/bin/flatpak run --branch=stable org.telegram.desktop -- @@u %u @@'),
        ['/usr/bin/flatpak', 'run', '--branch=stable', 'org.telegram.desktop', '--', '@@u', '@@']);
  });

  test('buildOverride antepone el lanzador a todas las líneas Exec', () {
    const src = '[Desktop Entry]\nName=Firefox\nExec=firefox %u\nDBusActivatable=true\n\n'
        '[Desktop Action new-window]\nName=Nueva ventana\nExec=firefox --new-window %u\n';
    final out = buildOverride(src);
    expect(out, contains('Exec=$excludeLauncher firefox %u'));
    expect(out, contains('Exec=$excludeLauncher firefox --new-window %u'));
    expect(out, isNot(contains('DBusActivatable')));
    expect(out, contains('X-CucuVPN-Excluded=true'));
    // La marca va dentro de [Desktop Entry], antes de la primera acción.
    expect(out.indexOf('X-CucuVPN-Excluded'), lessThan(out.indexOf('[Desktop Action')));
    // Aplicarlo dos veces no duplica el lanzador.
    expect(buildOverride(out).split(excludeLauncher).length, out.split(excludeLauncher).length);
  });

  test('encuentra los accesos ocultos de la misma app (Chrome)', () {
    final tmp = Directory.systemTemp.createTempSync('cucuvpn_alias_');
    try {
      final apps = Directory('${tmp.path}/applications')..createSync();
      File('${apps.path}/google-chrome.desktop').writeAsStringSync(
          '[Desktop Entry]\nType=Application\nName=Google Chrome\nExec=/usr/bin/google-chrome-stable %U\nStartupWMClass=google-chrome\n');
      File('${apps.path}/com.google.Chrome.desktop').writeAsStringSync(
          '[Desktop Entry]\nType=Application\nName=Google Chrome\nExec=/usr/bin/google-chrome-stable %U\nStartupWMClass=google-chrome\nNoDisplay=true\n');
      // Visible (no es un alias), otro programa o sin la misma clase: no cuentan.
      File('${apps.path}/google-chrome-beta.desktop').writeAsStringSync(
          '[Desktop Entry]\nType=Application\nName=Beta\nExec=/usr/bin/google-chrome-beta %U\nStartupWMClass=google-chrome\nNoDisplay=true\n');
      File('${apps.path}/otro.desktop').writeAsStringSync(
          '[Desktop Entry]\nType=Application\nName=Otro\nExec=/usr/bin/google-chrome-stable\nStartupWMClass=otra\nNoDisplay=true\n');
      final chrome = DesktopApp(
        id: 'google-chrome.desktop',
        name: 'Google Chrome',
        exec: '/usr/bin/google-chrome-stable %U',
        sourcePath: '${apps.path}/google-chrome.desktop',
      );
      expect(aliasDesktopFiles(chrome, dataDirs: [tmp.path]), ['${apps.path}/com.google.Chrome.desktop']);
      // Una app sin StartupWMClass no tiene alias.
      final sin = DesktopApp(id: 'otro.desktop', name: 'Otro', exec: '/usr/bin/x', sourcePath: '${apps.path}/otro.desktop');
      expect(aliasDesktopFiles(sin, dataDirs: [tmp.path]).where((a) => a.contains('Chrome')), isEmpty);
    } finally {
      tmp.deleteSync(recursive: true);
    }
  });

  test('binaryName reconoce env y flatpak', () {
    DesktopApp app(String exec) => DesktopApp(id: 'x.desktop', name: 'X', exec: exec, sourcePath: '/x');
    expect(app('env BAMF=1 /snap/bin/firefox %u').binaryName, 'firefox');
    expect(app('/usr/bin/flatpak run --branch=stable org.gimp.GIMP %U').binaryName, 'org.gimp.GIMP');
    expect(app('/usr/bin/code --new-window').binaryName, 'code');
  });

  test('reconoce Chrome ya abierto por su scope de GNOME o por su carpeta', () {
    final m = ProcessMatcher(
      scopeNames: {'app-gnome-google-chrome-', 'app-google-chrome-'},
      binaryName: 'google-chrome-stable',
      programDir: '/opt/google/chrome',
    );
    const otro = '0::/user.slice/user-1000.slice/user@1000.service/app.slice/app-gnome-syncbox-11469.scope\n';
    expect(
      m.matches(const ProcInfo(
        comm: 'chrome',
        exe: '/usr/bin/x',
        cgroup: '1:net_cls:/\n0::/user.slice/user-1000.slice/user@1000.service/app.slice/app-gnome-google\\x2dchrome-38085.scope\n',
      )),
      isTrue,
    );
    // Proceso principal en el scope que crea Chrome: se reconoce por la carpeta.
    expect(
      m.matches(const ProcInfo(
        comm: 'chrome',
        exe: '/opt/google/chrome/chrome',
        cgroup: '0::/user.slice/user-1000.slice/user@1000.service/app.slice/app-com.google.Chrome-38085.scope\n',
      )),
      isTrue,
    );
    // El crashpad de otra app Electron también se llama «chrome_crashpad_handler», pero no es Chrome.
    expect(m.matches(const ProcInfo(comm: 'chrome_crashpad', exe: '/tmp/.mount_SyncBox/chrome_crashpad_handler', cgroup: otro)), isFalse);
  });

  test('scope de snap', () {
    final app = DesktopApp(
      id: 'firefox_firefox.desktop', name: 'Firefox', exec: 'env BAMF=1 /snap/bin/firefox %u', sourcePath: '/x', snap: true);
    final m = ProcessMatcher.forApp(app);
    expect(
      m.matches(const ProcInfo(
        comm: 'Isolated Web Co',
        exe: '/snap/firefox/123/usr/lib/firefox/firefox',
        cgroup: '0::/user.slice/user-1000.slice/user@1000.service/app.slice/snap.firefox.firefox-1a2b.scope\n',
      )),
      isTrue,
    );
  });

  test('unescapeSystemd', () {
    expect(unescapeSystemd(r'app-gnome-google\x2dchrome-1.scope'), 'app-gnome-google-chrome-1.scope');
  });

  test('cleanOrphanedOverrides borra solo copias de CucuVPN de apps desinstaladas', () async {
    final tmp = Directory.systemTemp.createTempSync('cucuvpn_orphan_');
    try {
      final sysDir = Directory('${tmp.path}/sys')..createSync();
      final sysApps = Directory('${sysDir.path}/applications')..createSync();
      final userApps = Directory('${tmp.path}/user/applications')..createSync(recursive: true);

      // 1. App desinstalada con copia de CucuVPN (debe borrarse).
      File('${userApps.path}/brave-browser.desktop').writeAsStringSync(
          '[Desktop Entry]\nName=Brave\nExec=$excludeLauncher brave\nX-CucuVPN-Excluded=true\n');
      // 2. App del sistema que sigue instalada (NO debe borrarse).
      File('${sysApps.path}/firefox.desktop').writeAsStringSync('[Desktop Entry]\nName=Firefox\nExec=firefox\n');
      File('${userApps.path}/firefox.desktop').writeAsStringSync(
          '[Desktop Entry]\nName=Firefox\nExec=$excludeLauncher firefox\nX-CucuVPN-Excluded=true\n');
      // 3. App local de usuario con copia de seguridad (NO debe borrarse).
      File('${userApps.path}/syncbox.desktop').writeAsStringSync(
          '[Desktop Entry]\nName=SyncBox\nExec=$excludeLauncher syncbox\nX-CucuVPN-Excluded=true\n');
      File('${userApps.path}/syncbox.desktop.cucuvpn-copia').writeAsStringSync('[Desktop Entry]\nName=SyncBox\nExec=syncbox\n');
      // 4. Fichero propio del usuario sin marca de CucuVPN (NO debe borrarse).
      File('${userApps.path}/propia.desktop').writeAsStringSync('[Desktop Entry]\nName=Propia\nExec=propia\n');

      final removed = await cleanOrphanedOverrides(userDir: userApps.path, dataDirs: [sysDir.path]);
      expect(removed, ['brave-browser.desktop']);
      expect(File('${userApps.path}/brave-browser.desktop').existsSync(), isFalse);
      expect(File('${userApps.path}/firefox.desktop').existsSync(), isTrue);
      expect(File('${userApps.path}/syncbox.desktop').existsSync(), isTrue);
      expect(File('${userApps.path}/propia.desktop').existsSync(), isTrue);

      // removeAllLegacyOverrides quita las copias de CucuVPN y restaura las copias de seguridad.
      final cleaned = await removeAllLegacyOverrides(userDir: userApps.path);
      expect(cleaned.toSet(), {'firefox.desktop', 'syncbox.desktop'});
      expect(File('${userApps.path}/firefox.desktop').existsSync(), isFalse);
      expect(File('${userApps.path}/syncbox.desktop').readAsStringSync(), isNot(contains('X-CucuVPN-Excluded')));
      expect(File('${userApps.path}/syncbox.desktop.cucuvpn-copia').existsSync(), isFalse);
      expect(File('${userApps.path}/propia.desktop').existsSync(), isTrue);
    } finally {
      tmp.deleteSync(recursive: true);
    }
  });

  test('toRuleJson incluye los scopes de los accesos ocultos', () {
    final tmp = Directory.systemTemp.createTempSync('cucuvpn_rule_');
    try {
      final apps = Directory('${tmp.path}/applications')..createSync();
      File('${apps.path}/google-chrome.desktop').writeAsStringSync(
          '[Desktop Entry]\nType=Application\nName=Google Chrome\nExec=/usr/bin/google-chrome-stable %U\nStartupWMClass=google-chrome\n');
      File('${apps.path}/com.google.Chrome.desktop').writeAsStringSync(
          '[Desktop Entry]\nType=Application\nName=Google Chrome\nExec=/usr/bin/google-chrome-stable %U\nStartupWMClass=google-chrome\nNoDisplay=true\n');
      final chrome = DesktopApp(
        id: 'google-chrome.desktop',
        name: 'Google Chrome',
        exec: '/usr/bin/google-chrome-stable %U',
        sourcePath: '${apps.path}/google-chrome.desktop',
      );
      final rule = chrome.toRuleJson(dataDirs: [tmp.path]);
      expect(rule['id'], 'google-chrome.desktop');
      expect(rule['scopeNames'], containsAll(['app-gnome-google-chrome-', 'app-com.google.Chrome-']));
      expect(rule['binaryName'], 'google-chrome-stable');
    } finally {
      tmp.deleteSync(recursive: true);
    }
  });
}
