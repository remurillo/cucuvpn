import 'dart:io';

import 'i18n.dart';

/// Una dirección excluida de la VPN, ya normalizada.
/// Debe dar el mismo resultado que daemon/internal/targets (Normalize).
class ExcludedTarget {
  const ExcludedTarget._(this.kind, this.value);

  /// 'ip', 'net' o 'domain'.
  final String kind;
  final String value;

  String get label => switch (kind) {
        'ip' => tr('targets.kind_ip'),
        'net' => tr('targets.kind_net'),
        _ => tr('targets.kind_domain'),
      };

  /// Interpreta lo que pegaría un usuario: «root@203.0.113.5»,
  /// «https://dominio.com/ruta», «10.0.0.0/8», «dominio.com».
  /// Devuelve null si no es una IP, red ni dominio.
  static ExcludedTarget? parse(String raw) {
    var s = raw.trim().toLowerCase();
    if (s.isEmpty) return null;

    final net = _parseNet(s);
    if (net != null) return net;
    // «IP/número» con una máscara imposible: no tratarlo como IP con ruta.
    final slash0 = s.indexOf('/');
    if (slash0 > 0 &&
        RegExp(r'^\d+$').hasMatch(s.substring(slash0 + 1)) &&
        InternetAddress.tryParse(s.substring(0, slash0)) != null) {
      return null;
    }

    String host;
    if (s.contains('://')) {
      final u = Uri.tryParse(s);
      if (u == null || u.host.isEmpty) return null;
      host = u.host;
    } else {
      host = s;
      final at = host.lastIndexOf('@');
      if (at >= 0) host = host.substring(at + 1);
      final slash = host.indexOf('/');
      if (slash >= 0) host = host.substring(0, slash);
      if (host.startsWith('[')) {
        final end = host.indexOf(']');
        if (end > 0) host = host.substring(1, end);
      } else if (':'.allMatches(host).length == 1) {
        host = host.substring(0, host.indexOf(':'));
      }
    }
    if (host.startsWith('[') && host.endsWith(']')) host = host.substring(1, host.length - 1);

    final ip = InternetAddress.tryParse(host);
    if (ip != null) return ExcludedTarget._('ip', ip.address);

    if (host.startsWith('*.')) host = host.substring(2);
    if (host.endsWith('.')) host = host.substring(0, host.length - 1);
    if (!_validDomain(host) || !host.contains('.')) return null;
    return ExcludedTarget._('domain', host);
  }

  static ExcludedTarget? _parseNet(String s) {
    final i = s.indexOf('/');
    if (i <= 0) return null;
    final ip = InternetAddress.tryParse(s.substring(0, i));
    final bits = int.tryParse(s.substring(i + 1));
    if (ip == null || bits == null) return null;
    final max = ip.type == InternetAddressType.IPv4 ? 32 : 128;
    if (bits < 0 || bits > max) return null;
    if (bits == max) return ExcludedTarget._('ip', ip.address);
    // Se guarda tal cual; el servicio la normaliza a la dirección de red.
    return ExcludedTarget._('net', '${ip.address}/$bits');
  }

  static bool _validDomain(String s) {
    if (s.isEmpty || s.length > 253) return false;
    final label = RegExp(r'^[a-z0-9_]([a-z0-9_-]{0,61}[a-z0-9_])?$');
    return s.split('.').every(label.hasMatch);
  }
}
