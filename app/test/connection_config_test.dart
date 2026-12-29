import 'package:flutter_test/flutter_test.dart';
import 'package:loopchat/core/connection_config.dart';
import 'package:loopchat/core/relay_invite.dart';

void main() {
  test('a configured directory must be a credential-free WSS origin', () {
    // Account startup constructs the directory even before opening a chat.
    // An omitted optional publisher file must never strand a saved account.
    if (defaultRelayUrl.isEmpty) {
      expect(() => RelayInvite.create(defaultRelayUrl), throwsFormatException);
      return;
    }
    final invitation = RelayInvite.create(defaultRelayUrl);
    expect(invitation.server.scheme, 'wss');
    expect(invitation.server.host, isNotEmpty);
    expect(invitation.server.userInfo, isEmpty);
    expect(invitation.server.hasQuery, isFalse);
  });
}
