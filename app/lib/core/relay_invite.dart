import 'identity.dart';

/// A private invitation is a bearer capability, not proof of a friend's identity.
class RelayInvite {
  final Uri server;
  final String room;
  final String key;
  final bool host;
  final String? expectedIdentity;
  final bool directoryApproved;
  RelayInvite(
    this.server,
    this.room,
    this.key,
    this.host, {
    this.expectedIdentity,
    this.directoryApproved = false,
  }) {
    if ((expectedIdentity != null &&
            !RegExp(r'^[a-f0-9]{64}$').hasMatch(expectedIdentity!)) ||
        (directoryApproved && expectedIdentity == null)) {
      throw const FormatException('Invalid expected friend identity');
    }
    if (server.scheme != 'wss' ||
        server.host.isEmpty ||
        server.userInfo.isNotEmpty ||
        server.hasQuery ||
        server.hasFragment ||
        (server.path.isNotEmpty && server.path != '/') ||
        server.toString().length > 300 ||
        (server.hasPort && (server.port < 1 || server.port > 65535)) ||
        !RegExp(r'^[A-Za-z0-9_-]{24}$').hasMatch(room) ||
        !RegExp(r'^[A-Za-z0-9_-]{24}$').hasMatch(key)) {
      throw const FormatException(
        'Use a wss:// relay address and a valid private invitation',
      );
    }
  }
  factory RelayInvite.create(String server) =>
      RelayInvite(Uri.parse(server.trim()), randomId(), randomId(), true);
  factory RelayInvite.parse(String text) {
    if (text.length > 2000) throw const FormatException('Invitation too long');
    final uri = Uri.parse(text.trim());
    if (uri.scheme != 'loopchat' ||
        uri.host != 'relay' ||
        uri.path.isNotEmpty ||
        uri.hasFragment ||
        uri.queryParametersAll.values.any((v) => v.length != 1)) {
      throw const FormatException('Invalid LoopChat invitation');
    }
    return RelayInvite(
      Uri.parse(uri.queryParameters['server'] ?? ''),
      uri.queryParameters['room'] ?? '',
      uri.queryParameters['key'] ?? '',
      false,
    );
  }
  String get invitation => Uri(
    scheme: 'loopchat',
    host: 'relay',
    queryParameters: {'server': server.toString(), 'room': room, 'key': key},
  ).toString();
  String get id => '${server.host}:${server.hasPort ? server.port : 443}:$room';
  Uri get socketUri =>
      server.replace(path: '/v1/$room/${host ? 'host' : 'guest'}');
  Map<String, dynamic> toJson() => {
    'server': server.toString(),
    'room': room,
    'key': key,
    'host': host,
    if (expectedIdentity != null) 'identity': expectedIdentity,
    if (directoryApproved) 'directoryApproved': true,
  };
  factory RelayInvite.fromJson(Map<String, dynamic> j) => RelayInvite(
    Uri.parse(j['server'] as String),
    j['room'] as String,
    j['key'] as String,
    j['host'] as bool,
    expectedIdentity: j['identity'] as String?,
    directoryApproved: j['directoryApproved'] as bool? ?? false,
  );
}
