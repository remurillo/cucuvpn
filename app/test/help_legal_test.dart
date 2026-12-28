import 'package:cucu_vpn/i18n.dart';
import 'package:cucu_vpn/screens/help_screen.dart';
import 'package:cucu_vpn/screens/legal_screen.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    await CucuI18n.instance.init(savedCode: 'es');
    registerExtraLicenses();
  });

  testWidgets('la ayuda busca y enseña las órdenes para copiar', (tester) async {
    tester.view.physicalSize = const Size(1200, 2400);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(const MaterialApp(home: Scaffold(body: HelpScreen())));
    expect(find.text('Kill switch: bloquear Internet si se cae la VPN'), findsOneWidget);
    await tester.enterText(find.byType(TextField), 'nft delete');
    await tester.pumpAndSettle();
    expect(find.text('Importar un túnel (.conf)'), findsNothing);
    expect(find.text('sudo nft delete table inet cucuvpn'), findsOneWidget);
    expect(find.byTooltip('Copiar'), findsOneWidget);
  });

  testWidgets('licencias: avisos de terceros y la licencia de Go', (tester) async {
    tester.view.physicalSize = const Size(1200, 2400);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(const MaterialApp(home: LegalScreen()));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 300)));
    await tester.pumpAndSettle();
    expect(find.textContaining('Cloudflare, Inc.'), findsWidgets);
    expect(find.textContaining('Jason A. Donenfeld'), findsOneWidget);
    await tester.enterText(find.byType(TextField), 'go');
    await tester.pumpAndSettle();
    expect(find.text('Go'), findsOneWidget);
    await tester.enterText(find.byType(TextField), 'wstunnel');
    await tester.pumpAndSettle();
    expect(find.descendant(of: find.byType(ListTile), matching: find.text('wstunnel')), findsOneWidget);
  });
}
