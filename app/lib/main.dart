import 'ui/design_check.dart';
import 'ui/gif_check.dart';
import 'ui/update_check.dart';
import 'dart:convert';
import 'dart:async';
import 'dart:io';
import 'core/retryable_cleanup.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'controller.dart';
import 'platform/ble_transport.dart';
import 'platform/vault.dart';
import 'ui/loopchat_app.dart';
import 'core/account.dart';
import 'core/account_startup.dart';
import 'core/usage_agreement.dart';
import 'core/pending_deletions.dart';
import 'core/connection_config.dart';
import 'platform/online_directory.dart';
import 'platform/account_records.dart';
import 'platform/secure_storage.dart';
import 'platform/account_backup.dart';
import 'ui/account_screen.dart';
import 'ui/profile_widgets.dart';
import 'package:video_player/video_player.dart';
import 'package:video_player_media_kit/video_player_media_kit.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'core/identity.dart';
import 'core/models.dart';
import 'platform/windows_shortcut.dart';
import 'ui/background_check.dart';
import 'ui/startup_check.dart';
import 'ui/call_check.dart';
import 'ui/incoming_call_check.dart';

Future<void> main(List<String> arguments) async {
  // Diagnostic modes can access devices and write to a caller-supplied path.
  // Keep them out of a normal build, even if launched via a shortcut.
  const diagnostics = bool.fromEnvironment('LOOPCHAT_TEST_TOOLS');
  final args = diagnostics ? arguments : const <String>[];
  WidgetsFlutterBinding.ensureInitialized();
  if (Platform.isWindows &&
      args.length == 2 &&
      args[0] == '--incoming-popup-check') {
    await runIncomingCallPopupCheck(args[1]);
    return;
  }
  if (Platform.isWindows &&
      args.length == 2 &&
      args[0] == '--microphone-capture-check') {
    await runMicrophoneCaptureCheck(args[1]);
    return;
  }
  if (Platform.isLinux) {
    try {
      VideoPlayerMediaKit.ensureInitialized(linux: true);
    } catch (_) {
      // A broken optional system codec must not prevent opening encrypted chats.
      debugPrint(
        'Linux media codecs unavailable. Check the libmpv installation.',
      );
    }
  }
  if (Platform.isWindows && args.length == 2 && args[0] == '--gif-check') {
    await runNativeGifCheck(args[1]);
    return;
  }
  if (Platform.isWindows && args.length == 3 && args[0] == '--call-check') {
    await runNativeCallCheck(args[1], args[2]);
    return;
  }
  if (Platform.isWindows && args.length == 2 && args[0] == '--startup-check') {
    await runStartupCheck(args[1]);
    return;
  }
  if (Platform.isWindows && args.length == 4 && args[0] == '--update-check') {
    await runUpdateCheck(args[1], args[2], args[3]);
    return;
  }
  if (Platform.isWindows &&
      args.length == 2 &&
      args[0] == '--background-check') {
    await runBackgroundCheck(args[1]);
    return;
  }
  if (Platform.isWindows && args.length == 2 && args[0] == '--design-check') {
    await runDesignCheck(args[1]);
    return;
  }
  if (Platform.isWindows && args.length == 2 && args[0] == '--isolated-check') {
    runApp(
      MaterialApp(
        theme: loopTheme(false),
        home: const Scaffold(
          body: Center(
            child: Text('Checking LoopChat V0.25.5 in isolated storage…'),
          ),
        ),
      ),
    );
    final report = <String, dynamic>{
      'version': '0.25.5+27',
      'kind':
          'native Windows isolated storage/capability check; no remote device',
    };
    final reportFile = File(args[1]).absolute;
    await reportFile.parent.create(recursive: true);
    final directory = await reportFile.parent.createTemp('v021-isolated-');
    final keyName = 'loopchat.native-check.${randomId()}';
    const keys = loopSecureStorage;
    EncryptedVault? vault;
    try {
      final credentials = AccountCredentials(
        DeviceIdentity.generate(),
        randomBytes(32),
      );
      final secret = base64Encode(randomBytes(32));
      await keys.write(key: keyName, value: secret);
      if (await keys.read(key: keyName) != secret) {
        throw StateError('Protected storage check failed');
      }
      report['protectedStorage'] = true;
      vault = await EncryptedVault.openAccount(
        credentials,
        supportDirectory: directory,
      );
      vault.social.drafts['check'] = 'isolated private draft';
      vault.social.readReceipts = false;
      await vault.save();
      final reopened = await EncryptedVault.openAccount(
        credentials,
        supportDirectory: directory,
      );
      if (reopened.social.drafts['check'] != 'isolated private draft' ||
          reopened.social.readReceipts ||
          reopened.identity.id != credentials.identity.id) {
        throw StateError('Encrypted V0.25.0 persistence check failed');
      }
      report['encryptedPersistence'] = true;
      // Release-mode timing in a disposable vault, never the installed account.
      final peer = DeviceIdentity.generate();
      vault.friends[peer.id] = Friend(
        peer.id,
        'Synthetic latency peer',
        peer.certificate,
      );
      vault.agreementVersion = usageAgreementVersion;
      vault.agreementAcceptedAt = 1;
      for (var index = 0; index < 2000; index++) {
        vault.messages.add(
          ChatMessage(
            id: randomId(),
            peerId: peer.id,
            senderId: peer.id,
            text: 'x' * 2048,
            timestamp: 1000 + index,
            timelineOrder: index + 1,
            delivery: Delivery.delivered,
          ),
        );
      }
      await vault.save();
      await vault
          .encryptedBackup(); // Checkpoint the seeded fixture before timing.
      final samples = <int>[],
          fixture = LoopController(vault, credentials.identity);
      try {
        for (var index = 0; index < 8; index++) {
          final watch = Stopwatch()..start();
          await fixture.send(
            peer.id,
            'Synthetic native latency $index',
            onQueued: (_) => samples.add(watch.elapsedMicroseconds),
          );
        }
        final durable = await EncryptedVault.openAccount(
          credentials,
          supportDirectory: directory,
        );
        if (durable.messages.length != 2008) {
          throw StateError('Native journal restart failed');
        }
        report['nativeLocalSend'] = {
          'historyMessages': 2000,
          'durableQueuedMicroseconds': samples,
          'restartRecoveredMessages': durable.messages.length,
          'scope':
              'Actual release-mode AES and disk; local queue only, no network or notification timing',
        };
      } finally {
        await fixture.shutdown();
        fixture.dispose();
      }

      report['bluetooth'] = await const MethodChannel(
        'dev.loopchat/capabilities',
      ).invokeMapMethod<String, dynamic>('inspect');
      report['passed'] = true;
    } catch (error) {
      report['passed'] = false;
      report['error'] = error.toString();
    } finally {
      await vault?.eraseLocalData(eraseLegacyKeys: false);
      await keys.delete(key: keyName);
      // Only the freshly created, isolated check directory is removed.
      await directory.delete();
    }
    await reportFile.writeAsString(
      const JsonEncoder.withIndent('  ').convert(report),
      flush: true,
    );
    exit(report['passed'] == true ? 0 : 1);
  }
  if (Platform.isWindows &&
      args.length == 2 &&
      (args[0] == '--notification-check' || args[0] == '--alert-audio-check')) {
    final report = <String, dynamic>{
      'kind':
          'Actual Windows notification API; synthetic alert, no friend message',
      'version': '0.25.0',
    };
    runApp(
      const MaterialApp(
        home: Scaffold(
          body: Center(child: Text('Checking LoopChat notifications…')),
        ),
      ),
    );
    try {
      if (args[0] == '--alert-audio-check') {
        const audio = MethodChannel('dev.loopchat/background');
        await audio.invokeMethod<void>('messageSound');
        await Future<void>.delayed(const Duration(milliseconds: 650));
        await audio.invokeMethod<void>('ringCall', {'sound': true});
        await Future<void>.delayed(const Duration(milliseconds: 2600));
        await audio.invokeMethod<void>('cancelCall');
        report['bundledSoundPlaybackApiAccepted'] = true;
        report['physicalAudibilityVerified'] = false;
      }
      final plugin = FlutterLocalNotificationsPlugin();
      await plugin.initialize(
        settings: const InitializationSettings(
          windows: WindowsInitializationSettings(
            appName: 'LoopChat',
            appUserModelId: 'dev.loopchat.loopchat',
            guid: 'b8f62c97-83b6-47fa-925c-8f6dc8687c24',
          ),
        ),
      );
      await plugin.show(
        id: 14,
        title: 'LoopChat notification test',
        body: 'Local test alert. No friend message was sent.',
        notificationDetails: const NotificationDetails(
          windows: WindowsNotificationDetails(),
        ),
      );
      report['nativeApiAccepted'] = true;
      report['passed'] = true;
      await Future<void>.delayed(const Duration(seconds: 4));
    } catch (error) {
      report['passed'] = false;
      report['error'] = error.toString();
    }
    await File(args[1]).writeAsString(
      const JsonEncoder.withIndent('  ').convert(report),
      flush: true,
    );
    exit(report['passed'] == true ? 0 : 1);
  }
  if (Platform.isWindows && args.length == 3 && args[0] == '--media-check') {
    final player = VideoPlayerController.file(File(args[1]));
    final report = <String, dynamic>{
      'kind': 'Actual Windows native video playback; synthetic clip',
      'version': '0.25.0',
    };
    try {
      await player.initialize().timeout(const Duration(seconds: 15));
      await player.setVolume(0);
      await player.setLooping(true);
      runApp(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: SizedBox(
                width: 320,
                height: 240,
                child: VideoPlayer(player),
              ),
            ),
          ),
        ),
      );
      await player.play();
      await Future<void>.delayed(const Duration(milliseconds: 1200));
      final position = await player.position;
      report['muted'] = player.value.volume == 0;
      report['looping'] = player.value.isLooping;
      report['positionAdvanced'] = position != null && position > Duration.zero;
      report['passed'] =
          report['muted'] == true &&
          report['looping'] == true &&
          report['positionAdvanced'] == true;
    } catch (error) {
      report['passed'] = false;
      report['error'] = error.toString();
    } finally {
      await player.dispose();
    }
    await File(args[2]).writeAsString(
      const JsonEncoder.withIndent('  ').convert(report),
      flush: true,
    );
    exit(report['passed'] == true ? 0 : 1);
  }
  if (Platform.isWindows &&
      args.length == 2 &&
      (args[0] == '--self-check' || args[0] == '--radio-check')) {
    runApp(
      MaterialApp(
        theme: loopTheme(false),
        home: const Scaffold(
          body: Center(
            child: Text(
              'Checking LoopChat native storage and Bluetooth capabilities…',
            ),
          ),
        ),
      ),
    );
    final report = <String, dynamic>{
      'kind': 'native Windows local check; no remote-device exchange',
      'version': '0.25.0',
    };
    try {
      final vault = await EncryptedVault.open();
      await vault.save();
      final reopened = await EncryptedVault.open();
      if (reopened.identity.id != vault.identity.id ||
          reopened.profileName != vault.profileName) {
        throw StateError('Protected vault persistence failed');
      }
      report['protectedStoragePersistence'] = true;
      report['bluetooth'] = await const MethodChannel(
        'dev.loopchat/capabilities',
      ).invokeMapMethod<String, dynamic>('inspect');
      if (args[0] == '--radio-check') {
        final radio = BleTransport();
        var discovered = 0;
        final peers = radio.peers.listen((_) => discovered++);
        try {
          await radio.initialize();
          await radio.setDiscoverable(true);
          await radio.discover(duration: const Duration(seconds: 3));
          await Future<void>.delayed(const Duration(seconds: 3));
          report['nativeRadioStartStop'] = {
            'scanned': true,
            'advertised': radio.capabilities.peripheral,
            'compatibleDiscoveryEvents': discovered,
          };
        } finally {
          await peers.cancel();
          await radio.dispose();
        }
      }
      report['passed'] = true;
    } catch (error) {
      report['passed'] = false;
      report['error'] = error.toString();
    }
    await File(args[1]).writeAsString(
      const JsonEncoder.withIndent('  ').convert(report),
      flush: true,
    );
    exit(report['passed'] == true ? 0 : 1);
  }
  runApp(const LoopBootstrap());
  // Failure to write the user's desktop must never prevent opening chats.
  WindowsDesktopShortcut().ensure().catchError((Object _) {});
}

class LoopBootstrap extends StatefulWidget {
  const LoopBootstrap({super.key});
  @override
  State<LoopBootstrap> createState() => _LoopBootstrapState();
}

class _LoopBootstrapState extends State<LoopBootstrap>
    with WidgetsBindingObserver {
  LoopController? _controller;
  AccountBackup? _backup;
  String? _error;
  final _account = LocalAccount(const ProtectedAccountRecords());
  final _deletions = PendingDeletions(
    const ProtectedAccountRecords(),
    send: OnlineDirectory.submitDeletion,
    sign: OnlineDirectory.deletionTask,
  );
  final _logouts = PendingDeletions(
    const ProtectedAccountRecords(),
    send: OnlineDirectory.submitLogout,
    sign: OnlineDirectory.logoutTask,
    queueKey: 'loopchat.pending-logouts.v1',
  );
  Map<String, dynamic>? _accountInfo;
  bool _accountReady = false;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _deletions.start();
    _logouts.start();
    _open();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _deletions.retry();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _deletions.dispose();
    _logouts.dispose();
    super.dispose();
  }

  Future<void> _open() async {
    setState(() => _error = null);
    try {
      await clearPlaybackFiles();
      final startup = await loadStartupAccount(
        _account,
        hasExistingDatabase: EncryptedVault.hasExistingDatabase,
      );
      final info = startup.info;
      final credentials = startup.credentials;
      if (credentials == null) {
        if (mounted) {
          setState(() {
            _accountInfo = info;
            _accountReady = true;
          });
        }
        return;
      }
      await _enter(credentials, info!['username'] as String);
    } catch (error) {
      if (mounted) setState(() => _error = error.toString());
    }
  }

  Future<void> _enter(AccountCredentials credentials, String username) async {
    await _logouts.process();
    final vault = await EncryptedVault.openAccount(
      credentials,
      requireExisting: true,
    );
    final info = await _account.inspect();
    final createdAt = info?['createdAt'] as int?;
    if (createdAt != null && createdAt > 0) vault.social.joinedAt ??= createdAt;
    final controller = LoopController(vault, vault.identity);
    controller.accountUsername = username;
    controller.onLogout = () => _leave(delete: false);
    controller.onDeleteAccount = () => _leave(delete: true);
    if (defaultRelayUrl.isNotEmpty) {
    final backup = AccountBackup(
      _account,
      vault,
      OnlineDirectory(credentials.identity, defaultRelayUrl),
      username: () => controller.onlineUsername,
      allowed: () => controller.hasAcceptedAgreement,
      stateChanged: (state) => controller.accountSyncState = state,
      status: (value) {
        controller.backupStatus = value;
        controller.notifyListeners();
      },
    );
    _backup = backup;
    controller.onEnableAccountBackup = backup.enable;
    controller.onSetAccountPassword = backup.setPassword;
    controller.onBackupNow = backup.save;
    controller.onAgreementAccepted = () async {
      try {
        await backup.save();
      } catch (_) {}
    };
    } else {
      controller.backupStatus = 'Local account only. Online sync is disabled in this build.';
    }
    if (!mounted) {
      await _backup?.close();
      await controller.shutdown();
      return;
    }
    setState(() {
      _controller = controller;
      _accountReady = false;
    });
    // First recoverable sign-in must not wait for a two-minute edit timer.
    // Network failure leaves the local account intact and schedules a retry.
    unawaited(_backup?.start().catchError(controller.report));
    if (controller.hasAcceptedAgreement) await controller.resume();
  }

  Future<void> _submitAccount(
    String username,
    String password, {
    bool backup = false,
    bool registerOnline = false,
  }) async {
    username = normalizeUsername(username);
    AccountCredentials credentials;
    if (_accountInfo == null) {
      final vault = await EncryptedVault.open();
      credentials = await vault.migrationCredentials();
      if (registerOnline) {
        final directory = OnlineDirectory(
          credentials.identity,
          defaultRelayUrl,
        );
        try {
          await directory.register(username);
        } on SocketException {
          throw StateError(
            'Connect to the internet to register. Your handle has not been claimed.',
          );
        } finally {
          directory.close();
        }
        vault.social.onlineUsername = username;
      }
      if (registerOnline || defaultRelayUrl.isEmpty) {
        vault.profileName = username;
        vault.agreementVersion = usageAgreementVersion;
        vault.agreementAcceptedAt = DateTime.now().millisecondsSinceEpoch;
      }
      vault.profile.handle = username;
      await vault.save();
      await _account.create(
        username,
        password,
        credentials,
        enableRecovery: backup && password.isNotEmpty,
      );
      await EncryptedVault.removeLegacyKeys();
    } else {
      credentials = await _account.login(
        username,
        password,
        provisionRecovery: password.isNotEmpty,
      );
    }
    await _enter(credentials, username);
  }

  Future<void> _loginAccount(String username, String password) async {
    final saved = await _account.inspect();
    if (saved == null) {
      if (defaultRelayUrl.isEmpty) throw StateError('This build keeps accounts on this device. Create a local account first.');
      final credentials = await AccountBackup.restore(
        _account,
        defaultRelayUrl,
        username,
        password,
      );
      final recovered = (await _account.inspect())!;
      await _enter(credentials, recovered['username'] as String);
      return;
    }
    final credentials = await _account.login(
      username,
      password,
      provisionRecovery: password.isNotEmpty,
    );
    await _enter(credentials, saved['username'] as String);
  }

  bool _leaving = false;
  Future<void> Function()? _retryLeave;
  bool _finishingLeave = false;
  Future<void> _leave({required bool delete}) async {
    final controller = _controller;
    if (controller == null || _leaving) return;
    // A delete-only journal must be durable before the sole keys are erased.
    if (delete &&
        defaultRelayUrl.isNotEmpty &&
        (controller.hasAcceptedAgreement ||
            controller.store.social.onlineUsername.isNotEmpty)) {
      await _deletions.enqueue(controller.identity, defaultRelayUrl);
    }
    if (!delete) await _account.logout();
    _leaving = true;
    if (mounted) {
      setState(() {
        _controller = null;
        _accountReady = false;
        _error = null;
      });
    }
    final cleanup = RetryableCleanup();
    var prepared = false;
    _retryLeave = () async {
      if (!mounted || _finishingLeave) return;
      _finishingLeave = true;
      setState(() => _error = null);
      try {
        if (!prepared) {
          prepared = true;
          if (!delete) {
            try {
              await controller.recordLogout();
            } catch (_) {}
            try {
              await _backup?.save().timeout(const Duration(seconds: 3));
            } catch (_) {}
          }
        }
        // Do not enable another login until every old writer has drained.
        // Each successful cleanup is checkpointed; a failed native close or
        // disk flush leaves a private, retryable screen instead of a spinner.
        await cleanup.run({
          if (!delete && defaultRelayUrl.isNotEmpty)
            'logout-journal': () async {
              await _logouts.enqueue(controller.identity, defaultRelayUrl);
              _logouts.retry();
            },
          'backup': () async {
            await _backup?.close();
            _backup = null;
          },
          'controller': controller.shutdown,
        });
        try {
          await clearPlaybackFiles();
        } catch (_) {}
        await cleanup.run({
          'flush': () async {
            if (controller.store is EncryptedVault) {
              await (controller.store as EncryptedVault).flush();
            }
          },
        });
        if (delete) {
          // Erase encrypted files before deleting their only key. If either
          // stage fails, retry that stage without repeating completed erasure.
          await cleanup.run({
            'erase': () =>
                (controller.store as EncryptedVault).eraseLocalData(),
          });
          await cleanup.run({'delete-account': _account.delete});
          _deletions.retry();
        }
        final info = await _account.inspect();
        controller.dispose();
        _leaving = false;
        if (mounted) {
          setState(() {
            _accountInfo = info;
            _accountReady = true;
          });
        }
        _retryLeave = null;
      } catch (error) {
        if (mounted) setState(() => _error = error.toString());
      } finally {
        _finishingLeave = false;
      }
    };
    await _retryLeave!();
  }

  @override
  Widget build(BuildContext context) {
    if (_controller != null) return LoopChatApp(controller: _controller!);
    if (_accountReady) {
      return AccountScreen(
        key: ValueKey(_accountInfo?['username']),
        username: _accountInfo?['username'] as String?,
        passwordProtected: _accountInfo?['passwordProtected'] as bool? ?? true,
        onSubmit: _submitAccount,
        onLogin: _loginAccount,
        online: defaultRelayUrl.isNotEmpty,
        onCreate: (username, password, backup) => _submitAccount(
          username,
          password,
          backup: backup && defaultRelayUrl.isNotEmpty,
          registerOnline: defaultRelayUrl.isNotEmpty,
        ),
      );
    }
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: loopTheme(false),
      home: Scaffold(
        body: Center(
          child: Padding(
            padding: const EdgeInsets.all(32),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(Icons.all_inclusive_rounded, size: 64, color: mint),
                const SizedBox(height: 20),
                const Text(
                  'LoopChat',
                  style: TextStyle(fontSize: 30, fontWeight: FontWeight.bold),
                ),
                const SizedBox(height: 20),
                if (_error == null) ...[
                  const CircularProgressIndicator(),
                  const SizedBox(height: 16),
                  Text(_leaving ? 'Logging out…' : 'Opening LoopChat…'),
                ] else ...[
                  Text(
                    _leaving
                        ? 'Account cleanup paused. Retry to finish safely.'
                        : 'Protected storage could not be opened. Your data has not been reset.',
                  ),
                  const SizedBox(height: 12),
                  SelectableText(_error!),
                  const SizedBox(height: 20),
                  FilledButton(
                    onPressed: _retryLeave ?? _open,
                    child: const Text('Retry'),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}
