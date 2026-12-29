import 'package:livekit_client/livekit_client.dart' as lk;

class CallMicrophoneException implements Exception {
  final String message;
  const CallMicrophoneException(this.message);
  @override
  String toString() => message;
}

bool localMicrophoneCapturing(Iterable<lk.TrackPublication> publications) =>
    publications.any((publication) {
      final track = publication.track;
      return publication.source == lk.TrackSource.microphone &&
          track is lk.LocalAudioTrack &&
          track.isActive &&
          !track.muted &&
          track.mediaStreamTrack.enabled;
    });

/// Publication.muted is asynchronously updated signaling metadata. The local
/// capture state can already be live while that metadata still says muted.
Future<void> ensureCallMicrophoneCapture(
  lk.LocalTrackPublication? publication,
) async {
  final track = publication?.track;
  if (track is! lk.LocalAudioTrack || track.isDisposed) {
    throw const CallMicrophoneException(
      'Microphone capture did not start. Try unmuting again.',
    );
  }
  if (!track.isActive) await track.restartTrack();
  if (track.muted) await track.unmute();
  // Some desktop sources are created disabled. Starting capture alone does
  // not enable their native track; explicitly enable the user's chosen input.
  await track.enable();
  if (!track.isActive || track.muted || !track.mediaStreamTrack.enabled) {
    throw const CallMicrophoneException(
      'Microphone capture did not start. Choose your microphone in Call devices.',
    );
  }
}

/// Bind the chosen input to capture constraints. Selecting a desktop ADM input
/// alone is insufficient: starting a track without a sourceId selects device 0.
Future<lk.MediaDevice?> resolveCallInput(
  Future<List<lk.MediaDevice>> Function() enumerate,
  String? preferred, {
  bool systemManaged = false,
  void Function()? onFallback,
}) async {
  // iOS can report no available inputs until capture activates AVAudioSession.
  // Let the SDK request permission and start the system route first; a saved
  // desktop device ID must never prevent an iPhone/iPad microphone starting.
  if (systemManaged) return null;
  final inputs = (await enumerate())
      .where((d) => d.kind == 'audioinput')
      .toList();
  if (inputs.isEmpty) {
    throw const CallMicrophoneException(
      'No microphone is available. Connect a microphone and open Call devices.',
    );
  }
  if (preferred != null) {
    for (final input in inputs) {
      if (input.deviceId == preferred) return input;
    }
    onFallback?.call();
  }
  return inputs.where((input) => input.deviceId == 'default').firstOrNull ??
      inputs.first;
}
