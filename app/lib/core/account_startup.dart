import 'dart:convert';
import 'account.dart';

typedef StartupAccount = ({
  Map<String, dynamic>? info,
  AccountCredentials? credentials,
});

/// A temporarily unavailable protected store must not turn an existing vault
/// into a new-account form. This path never creates, deletes or rewrites keys.
Future<StartupAccount> loadStartupAccount(
  LocalAccount account, {
  required Future<bool> Function() hasExistingDatabase,
  Future<void> Function()? retryDelay,
}) async {
  final existing = await hasExistingDatabase();
  var sawRecord = false;
  Map<String, dynamic>? info;
  for (var attempt = 0; attempt < 3; attempt++) {
    info = await account.inspect();
    sawRecord |= info != null;
    if (info != null) {
      final session = await account.records.read(LocalAccount.sessionKey);
      if (session != null) {
        return (
          info: info,
          credentials: AccountCredentials.fromJson(
            Map<String, dynamic>.from(jsonDecode(session) as Map),
          ),
        );
      }
    } else if (!existing && !sawRecord) {
      return (info: null, credentials: null);
    }
    if (attempt < 2) {
      if (retryDelay != null) {
        await retryDelay();
      } else {
        await Future<void>.delayed(const Duration(milliseconds: 120));
      }
    }
  }
  // Explicit logout retains its account record and still requires local login.
  if (info != null) return (info: info, credentials: null);
  // Older installations may legitimately need to set up local login while
  // retaining their existing identity. Do not block that migration.
  if (!sawRecord &&
      await account.records.read('loopchat.identity.v3') != null &&
      await account.records.read('loopchat.storage-key.v3') != null) {
    return (info: null, credentials: null);
  }
  throw StateError(
    'Your saved account database was found, but protected sign-in data is '
    'temporarily unavailable. Retry opening LoopChat. Your account and '
    'messages have not been reset.',
  );
}
