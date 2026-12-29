/// Public origins only. Never put credentials in Flutter defines.
const defaultRelayUrl = String.fromEnvironment('LOOPCHAT_RELAY_URL');
const callOrigin = String.fromEnvironment('LOOPCHAT_LIVEKIT_URL');
bool trustedCallOrigin(Uri url, String origin) =>
    origin.isNotEmpty &&
    url.scheme == 'wss' && url.host.isNotEmpty && url.userInfo.isEmpty &&
    !url.hasFragment && !url.hasQuery && (url.path == '' || url.path == '/') &&
    url.replace(path: '').toString() == origin.replaceFirst(RegExp(r'/$'), '');
