import 'connection_config.dart';

class ServerInvite {
  static final _origin = Uri.parse(defaultRelayUrl);
  static final host = _origin.host;
  static final _code = RegExp(r'^[A-Za-z0-9_-]{24}$');
  static String link(String code) {
    if (!_code.hasMatch(code)) {
      throw const FormatException('Invalid server invite');
    }
    if (host.isEmpty) return code;
    return _origin.replace(scheme: 'https', path: '/invite/$code').toString();
  }

  static String? parse(String input) {
    final value = input.trim();
    if (_code.hasMatch(value)) return value;
    final uri = Uri.tryParse(value);
    if (uri == null ||
        uri.scheme != 'https' ||
        uri.host != host ||
        host.isEmpty || uri.port != (_origin.hasPort ? _origin.port : 443) ||
        uri.userInfo.isNotEmpty ||
        uri.hasQuery ||
        uri.hasFragment ||
        uri.pathSegments.length != 2 ||
        uri.pathSegments.first != 'invite' ||
        !_code.hasMatch(uri.pathSegments.last)) {
      return null;
    }
    return uri.pathSegments.last;
  }
}
