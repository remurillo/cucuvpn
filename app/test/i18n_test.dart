import 'dart:io';

import 'package:cucu_vpn/daemon_client.dart';
import 'package:cucu_vpn/i18n.dart';
import 'package:cucu_vpn/split_words.dart';
import 'package:cucu_vpn/vpn_state.dart';
import 'package:cucu_vpn/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

Map<String, String> _conf(String code) => CucuI18n.parseConf(File('assets/idiomas/$code.conf').readAsStringSync());

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  tearDown(() async {
    // Siempre de vuelta a español para no contaminar otros tests.
    await CucuI18n.instance.init(savedCode: 'es');
  });

  test('es.conf y en.conf tienen exactamente las mismas claves', () {
    final es = _conf('es'), en = _conf('en');
    expect(es.keys.where((k) => !en.containsKey(k)), isEmpty, reason: 'faltan en en.conf');
    expect(en.keys.where((k) => !es.containsKey(k)), isEmpty, reason: 'sobran en en.conf');
    // Las variables {así} deben ser las mismas en las dos traducciones.
    final vars = RegExp(r'\{(\w+)\}');
    for (final k in es.keys) {
      final a = vars.allMatches(es[k]!).map((m) => m[1]).toSet();
      final b = vars.allMatches(en[k]!).map((m) => m[1]).toSet();
      expect(b, a, reason: 'variables distintas en «$k»');
    }
  });

  test('toda clave que usa el código existe en es.conf', () {
    final es = _conf('es');
    final missing = <String>[];
    final files = Directory('lib').listSync(recursive: true).whereType<File>().where((f) => f.path.endsWith('.dart'));
    for (final f in files) {
      final src = f.readAsStringSync();
      for (final m in RegExp(r"""\btr\('([a-z0-9_.]+)'""").allMatches(src)) {
        if (!es.containsKey(m[1])) missing.add('${f.path}: ${m[1]}');
      }
      for (final m in RegExp(r"""\btrMode\('([a-z0-9_.]+)'""").allMatches(src)) {
        for (final suf in ['exclude', 'include']) {
          if (!es.containsKey('${m[1]}_$suf')) missing.add('${f.path}: ${m[1]}_$suf');
        }
      }
      for (final m in RegExp(r"""\btrCount\('([a-z0-9_.]+)'""").allMatches(src)) {
        for (final suf in ['one', 'other']) {
          if (!es.containsKey('${m[1]}_$suf')) missing.add('${f.path}: ${m[1]}_$suf');
        }
      }
    }
    // Claves que se montan con el nombre de un enum o de un acento.
    for (final k in ['nav.home', 'nav.tunnels', 'nav.speed', 'nav.help', 'nav.settings']) {
      if (!es.containsKey(k)) missing.add(k);
    }
    // Ayuda: help.<id>_title y help.<id>_body.
    for (final id in ['import', 'connect', 'apps', 'targets', 'mode', 'killswitch', 'leaks', 'speed', 'language', 'tray', 'uninstall', 'problems']) {
      for (final suf in ['title', 'body']) {
        if (!es.containsKey('help.${id}_$suf')) missing.add('help.${id}_$suf');
      }
    }
    for (final suf in ['address', 'dns', 'mtu', 'endpoint', 'allowedips']) {
      if (!es.containsKey('tunnels.field_$suf')) missing.add('tunnels.field_$suf');
    }
    for (final key in [
      'nav', 'title', 'subtitle', 'pill', 'mark_tip', 'unmark_tip', 'open_now_tip', 'filter', 'will_open', 'back',
      'apps_info', 'no_apps', 'no_apps_message', 'targets_info', 'targets_title', 'no_targets', 'no_targets_message',
    ]) {
      for (final suf in ['exclude', 'include']) {
        if (!es.containsKey('split.${key}_$suf')) missing.add('split.${key}_$suf');
      }
    }
    expect(missing, isEmpty);
  });

  test('español por defecto, inglés al momento, plurales y modos', () async {
    final i18n = CucuI18n.instance;
    await i18n.init();
    expect(i18n.resolvedCode, 'es');
    expect(tr('nav.settings'), 'Ajustes');
    expect(SplitWords(false).appsCount(0), 'Ninguna app excluida');
    expect(SplitWords(false).appsCount(1), '1 app excluida');
    expect(SplitWords(true).targetsCount(3), '3 direcciones elegidas');
    expect(SplitWords(false).sidebar(1, 2), '1 app y 2 direcciones fuera');
    expect(formatBytes(1536), '1,5 KB');

    i18n.setLanguage('en');
    expect(tr('nav.settings'), 'Settings');
    expect(SplitWords(false).navLabel, 'Outside the VPN');
    expect(SplitWords(true).appsCount(2), '2 chosen apps');
    expect(SplitWords(true).sidebar(0, 1), '0 apps and 1 address through the VPN');
    expect(formatBytes(1536), '1.5 KB');
    expect(formatDuration(const Duration(hours: 1, minutes: 5)), '1 h 05 min');
  });

  test('un idioma propio en idiomas/fr.conf cae al español en lo que falte', () async {
    final tmp = await Directory.systemTemp.createTemp('cucuvpn_i18n_');
    try {
      final i18n = CucuI18n.instance;
      await i18n.init(supportDir: tmp);
      final tpl = await i18n.exportTemplateFile();
      expect(p.basename(tpl.path), 'plantilla_es.conf');

      File(p.join(tmp.path, 'idiomas', 'fr.conf')).writeAsStringSync('''
meta.code = fr
meta.name = French
meta.native_name = Français
nav.settings = Paramètres
''');
      await i18n.reloadExternalLanguages();
      expect(i18n.availableLanguages.map((l) => l.code), containsAll(['es', 'en', 'fr']));
      // La plantilla no cuenta como idioma.
      expect(i18n.availableLanguages.map((l) => l.code), isNot(contains('plantilla_es')));

      i18n.setLanguage('fr');
      expect(tr('nav.settings'), 'Paramètres');
      expect(tr('nav.tunnels'), 'Túneles');
    } finally {
      await tmp.delete(recursive: true);
    }
  });

  test('AppState guarda el idioma en ajustes.json', () async {
    final tmp = await Directory.systemTemp.createTemp('cucuvpn_lang_');
    try {
      final a = AppState(dataDir: tmp);
      await a.init();
      expect(a.languageCode, 'es');
      a.setLanguageCode('en');
      expect(tr('nav.home'), 'Home');
      a.dispose();
      await Future<void>.delayed(const Duration(milliseconds: 100));

      await CucuI18n.instance.init(savedCode: 'es');
      final b = AppState(dataDir: tmp);
      await b.init();
      expect(b.languageCode, 'en');
      expect(tr('nav.home'), 'Home');
      b.dispose();
    } finally {
      await tmp.delete(recursive: true);
    }
  });

  test('mensajes del servicio: traducidos, anidados y con respaldo en español', () async {
    final i18n = CucuI18n.instance;
    await i18n.init();
    final j = {
      'state': 'blocked',
      'error': 'No se pudo conectar: no autorizado para gestionar la VPN',
      'errorMsg': {
        'code': 'state.connect_failed',
        'args': {'error': {'code': 'auth.denied'}},
      },
      'warnings': ['El túnel no tiene IPv6: …', 'texto viejo'],
      'warningMsgs': [
        {'code': 'tunnel.no_ipv6'},
        {'code': 'codigo.que.no.existe'},
      ],
    };
    expect(VpnStatus.fromJson(j).error, 'No se pudo conectar: no autorizado para gestionar la VPN');

    i18n.setLanguage('en');
    final st = VpnStatus.fromJson(j);
    expect(st.error, 'Could not connect: not authorized to manage the VPN');
    expect(st.warnings.first, startsWith('The tunnel has no IPv6'));
    // Un código desconocido (servicio más nuevo que la app) usa el texto en español.
    expect(st.warnings.last, 'texto viejo');
    // Un servicio antiguo, sin códigos: se muestra su texto.
    expect(VpnStatus.fromJson({'state': 'error', 'error': 'algo'}).error, 'algo');
    expect(
      trService({
        'code': 'wg.line',
        'args': {'line': '3', 'error': {'code': 'wg.bad_mtu', 'args': {'value': '12'}}},
      }),
      'line 3: invalid MTU: “12”',
    );
  });
}
