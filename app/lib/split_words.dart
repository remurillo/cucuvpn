import 'package:material_ui/material_ui.dart';

import 'i18n.dart';
import 'vpn_state.dart';

/// Textos que cambian según el modo de reparto: en «excluir» lo seleccionado
/// sale fuera de la VPN; en «incluir» es lo único que va por ella.
/// Los textos están en `assets/idiomas/*.conf` (claves `split.*_exclude` / `_include`).
class SplitWords {
  const SplitWords(this.include);
  factory SplitWords.of(AppState s) => SplitWords(s.includeMode);

  final bool include;

  String _t(String key, [Map<String, Object?>? params]) => trMode('split.$key', include, params);

  String get navLabel => _t('nav');
  String get dashTitle => _t('title');
  String get dashSubtitle => _t('subtitle');

  String get pill => _t('pill');
  IconData get pillIcon => include ? Icons.vpn_lock_rounded : Icons.call_split_rounded;
  Color get pillColor => include ? const Color(0xFF22C55E) : const Color(0xFFF59E0B);

  String get markTip => _t('mark_tip');
  String get unmarkTip => _t('unmark_tip');
  String get openNowTip => _t('open_now_tip');
  String get filter => _t('filter');

  String willOpen(String name) => _t('will_open', {'name': name});
  String back(String name) => _t('back', {'name': name});

  String get appsInfo => _t('apps_info');
  String get noApps => _t('no_apps');
  String get noAppsMessage => _t('no_apps_message');

  String get targetsInfo => _t('targets_info');
  String get targetsTitle => _t('targets_title');
  String get noTargets => _t('no_targets');
  String get noTargetsMessage => _t('no_targets_message');

  String appsCount(int n) => trCount('split.apps_count_${include ? 'include' : 'exclude'}', n);
  String targetsCount(int n) => trCount('split.targets_count_${include ? 'include' : 'exclude'}', n);

  /// Frase de la barra lateral: «2 apps y 3 direcciones fuera».
  String sidebar(int apps, int targets) => trMode('sidebar.summary', include, {
        'apps': trCount('sidebar.apps', apps),
        'targets': trCount('sidebar.targets', targets),
      });
}
