import 'dart:io';

import 'package:cucu_vpn/i18n.dart';
import 'package:cucu_vpn/screens/update_ui.dart';
import 'package:cucu_vpn/update.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async => CucuI18n.instance.init(savedCode: 'es'));
  tearDown(() => appUpdater = null);

  testWidgets('aviso y tarjeta de Ajustes cuando hay versión nueva', (tester) async {
    tester.view.physicalSize = const Size(1000, 1200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final tmp = Directory.systemTemp.createTempSync('cucuvpn-update-ui');
    addTearDown(() => tmp.deleteSync(recursive: true));
    appUpdater = Updater(supportDir: tmp, downloadDir: tmp, platform: 'linux-amd64-deb')
      ..available = const UpdateInfo(version: '9.9.9', notes: 'Novedades de prueba', name: 'x.deb', sha256: '', size: 1);
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(body: ListView(children: const [UpdateBanner(), UpdateSettingsCard()])),
    ));
    expect(find.text('CucuVPN 9.9.9 disponible'), findsNWidgets(2));
    expect(find.text('Novedades de prueba'), findsOneWidget);
    expect(find.text('Actualizar'), findsNWidgets(2));
    expect(find.text('Buscar versiones nuevas'), findsOneWidget);
  });

  testWidgets('sin actualizador no se ve nada', (tester) async {
    await tester.pumpWidget(const MaterialApp(home: Scaffold(body: Column(children: [UpdateBanner(), UpdateSettingsCard()]))));
    expect(find.byType(SwitchListTile), findsNothing);
  });
}
