import 'dart:io';
import 'package:flutter/services.dart';
import 'external_links.dart';

enum AppleUpdateChannel { appStore, testFlight, sideStore, development }

/// App Store/TestFlight delegate to Apple. An explicitly configured iPhone
/// SideStore build opens only LoopChat's fixed source through the native bridge.
/// A missing distribution channel is never reported as already up to date.
class AppleUpdates {
  static const _channel = MethodChannel('dev.loopchat/sharing');
  static const sideStoreSource =
      'https://raw.githubusercontent.com/definatlynotrayyan-byte/loopchat-releases/main/apple-source.json';
  final String appStoreId, testFlightCode, distribution;
  final bool? supportsSideStore;
  const AppleUpdates({
    this.supportsSideStore,
    this.appStoreId = const String.fromEnvironment(
      'LOOPCHAT_APPLE_APP_STORE_ID',
    ),
    this.testFlightCode = const String.fromEnvironment(
      'LOOPCHAT_APPLE_TESTFLIGHT_CODE',
    ),
    this.distribution = const String.fromEnvironment(
      'LOOPCHAT_APPLE_UPDATE_CHANNEL',
      defaultValue: 'development',
    ),
  });

  Future<AppleUpdateStatus> inspect() async {
    final info =
        await _channel.invokeMapMethod<String, dynamic>('appleUpdateInfo') ??
        {};
    // iOS TestFlight may omit a receipt until a purchase. The publisher's
    // explicit signed-build channel is the fallback when it is absent.
    final nativeDistribution = info['distribution'];
    final effectiveDistribution =
        ['app-store', 'testflight'].contains(nativeDistribution)
        ? nativeDistribution
        : distribution;
    final channel = switch (effectiveDistribution) {
      'app-store' => AppleUpdateChannel.appStore,
      'testflight' => AppleUpdateChannel.testFlight,
      'sidestore' when supportsSideStore ?? Platform.isIOS =>
        AppleUpdateChannel.sideStore,
      _ => AppleUpdateChannel.development,
    };
    final version = info['version'];
    final safeVersion =
        version is String &&
            RegExp(
              r'^\d+\.\d+\.\d+(?:[-+][A-Za-z0-9.+-]+)?$',
            ).hasMatch(version) &&
            version.length <= 80
        ? version
        : null;
    final validId = RegExp(r'^[1-9][0-9]{5,15}$').hasMatch(appStoreId);
    final validCode = RegExp(r'^[A-Za-z0-9]{8}$').hasMatch(testFlightCode);
    final uri = switch (channel) {
      AppleUpdateChannel.appStore when validId => Uri.https(
        'apps.apple.com',
        '/app/id$appStoreId',
      ),
      AppleUpdateChannel.testFlight when validCode => Uri.https(
        'testflight.apple.com',
        '/join/$testFlightCode',
      ),
      AppleUpdateChannel.sideStore => Uri(
        scheme: 'sidestore',
        host: 'source',
        queryParameters: {'url': sideStoreSource},
      ),
      _ => null,
    };
    return AppleUpdateStatus(channel, safeVersion, uri);
  }

  Future<void> open(AppleUpdateStatus status) async {
    final destination = status.destination;
    if (destination == null) return;
    if (status.channel == AppleUpdateChannel.sideStore) {
      if (!(supportsSideStore ?? Platform.isIOS) ||
          destination !=
              Uri(
                scheme: 'sidestore',
                host: 'source',
                queryParameters: {'url': sideStoreSource},
              )) {
        throw const FormatException('Invalid LoopChat update source.');
      }
      await _channel.invokeMethod<void>('openSideStoreSource');
      return;
    }
    await ExternalLinks.open(destination.toString());
  }
}

class AppleUpdateStatus {
  final AppleUpdateChannel channel;
  final String? version;
  final Uri? destination;
  const AppleUpdateStatus(this.channel, this.version, this.destination);
  String get action => switch (channel) {
    AppleUpdateChannel.testFlight => 'Open TestFlight',
    AppleUpdateChannel.sideStore => 'Open SideStore updates',
    _ => 'Check in App Store',
  };
  String get explanation {
    if (channel == AppleUpdateChannel.sideStore) {
      return 'Open the LoopChat source in SideStore, then tap Update when a new version is available. Keep the same Apple Account and this installation to retain your account and chats. Free signing still needs regular refreshes.';
    }
    if (destination != null) {
      return channel == AppleUpdateChannel.testFlight
          ? 'TestFlight checks for the latest beta and installs it over this app. Your account and chats stay on this device.'
          : 'The App Store checks for available updates and installs them over this app. You can also enable automatic updates in your device settings.';
    }
    return channel == AppleUpdateChannel.development
        ? 'This is a development build. Apple updates are not published for it yet. Install the next signed build over this app using the same app identity. Keep this installation to preserve your account and chats.'
        : 'The Apple update listing is missing from this build. Ask for a corrected signed build; keep this installation to preserve your account and chats.';
  }
}
