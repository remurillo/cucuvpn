import 'dart:io';
import 'dart:ui' as ui;

// ignore: deprecated_member_use
import 'package:flutter/material.dart' as fm show DefaultMaterialLocalizations;
import 'package:flutter/rendering.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import 'i18n.dart';
import 'screens/home.dart';
import 'screens/legal_screen.dart';
import 'theme.dart';
import 'update.dart';
import 'vpn_state.dart';
import 'window_bar.dart';

/// Directorio de datos: ~/.local/share/cucuvpn (o bajo $XDG_DATA_HOME).
Future<Directory> resolveDataDir() async {
  final home = Platform.environment['HOME'] ?? '.';
  final xdg = Platform.environment['XDG_DATA_HOME'];
  final base = (xdg != null && xdg.trim().isNotEmpty) ? xdg.trim() : p.join(home, '.local', 'share');
  final dir = Directory(p.join(base, 'cucuvpn'));
  await dir.create(recursive: true);
  // Contiene configuraciones con claves privadas: solo para el usuario.
  await Process.run('chmod', ['700', dir.path]);
  return dir;
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  registerExtraLicenses();
  try {
    final state = AppState(dataDir: await resolveDataDir());
    await state.init();
    registerTrayHandler(state.toggle);
    final home = Platform.environment['HOME'] ?? '.';
    final cache = Platform.environment['XDG_CACHE_HOME'];
    appUpdater = Updater(
      supportDir: state.dataDir,
      downloadDir: Directory(p.join(cache != null && cache.trim().isNotEmpty ? cache.trim() : p.join(home, '.cache'), 'cucuvpn')),
    )..start();

    final shot = Platform.environment['CUCU_SCREENSHOT'];
    if (shot != null && shot.isNotEmpty) {
      runApp(RepaintBoundary(key: _shotKey, child: CucuVpnApp(state: state)));
      _screenshotAndExit(shot);
    } else {
      runApp(CucuVpnApp(state: state));
    }
  } catch (e) {
    runApp(_StartupError(error: '$e'));
  }
}

final _shotKey = GlobalKey();

/// CUCU_SCREENSHOT=/ruta.png: guarda una captura real y sale (para revisar el diseño).
/// CUCU_SCREENSHOT_SCALE=2 la hace a doble resolución (para la web) y
/// CUCU_SCREENSHOT_DELAY=12 espera 12 s en vez de 4 (por ejemplo, a mitad del test de velocidad).
Future<void> _screenshotAndExit(String path) async {
  final delay = double.tryParse(Platform.environment['CUCU_SCREENSHOT_DELAY'] ?? '') ?? 4;
  await Future<void>.delayed(Duration(milliseconds: (delay * 1000).round()));
  final boundary = _shotKey.currentContext!.findRenderObject()! as RenderRepaintBoundary;
  final scale = double.tryParse(Platform.environment['CUCU_SCREENSHOT_SCALE'] ?? '') ?? 1;
  final image = await boundary.toImage(pixelRatio: scale);
  final png = await image.toByteData(format: ui.ImageByteFormat.png);
  await File(path).writeAsBytes(png!.buffer.asUint8List());
  exit(0);
}

class CucuVpnApp extends StatelessWidget {
  const CucuVpnApp({super.key, required this.state});
  final AppState state;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([state, CucuI18n.instance]),
      builder: (context, _) {
        final (light, dark, mode) = buildThemes(state.theme, state.accent);
        final effectiveDark = mode == ThemeMode.dark ||
            (mode == ThemeMode.system &&
                WidgetsBinding.instance.platformDispatcher.platformBrightness == Brightness.dark);
        syncTitleBar(effectiveDark ? dark : light);
        return MaterialApp(
          title: 'CucuVPN',
          debugShowCheckedModeBanner: false,
          theme: light,
          darkTheme: dark,
          themeMode: mode,
          localizationsDelegates: const [fm.DefaultMaterialLocalizations.delegate],
          home: HomeScreen(state: state),
        );
      },
    );
  }
}

class _StartupError extends StatelessWidget {
  const _StartupError({required this.error});
  final String error;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      theme: cucuTheme(Brightness.dark),
      home: Scaffold(
        body: Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Text(tr('startup.error', {'error': error}, 'No se pudo iniciar CucuVPN:\n\n{error}'), textAlign: TextAlign.center),
          ),
        ),
      ),
    );
  }
}
