import 'package:livekit_client/livekit_client.dart';

/// Signaling metadata is only an admission check. LiveKit 2.13.1 skips
/// cryptors for AV1. Nothing here authorizes subscribing or rendering.
bool secureAnnouncement(TrackType kind, String mime, EncryptionType mode) =>
    mode == EncryptionType.kGcm &&
    switch (kind) {
      TrackType.AUDIO => mime.toLowerCase() == 'audio/opus',
      TrackType.VIDEO => const {
        'video/vp8',
        'video/h264',
      }.contains(mime.toLowerCase()),
      TrackType.DATA => false,
    };

/// A signaling-only lease must never acquire a sender or receiver. Even a
/// kOk notification is unexpected here. Reconnect needs a new MLS check.
bool stopSecureInspection(RoomEvent event) => switch (event) {
  TrackPublishedEvent(:final publication) => !secureAnnouncement(
    publication.kind,
    publication.mimeType,
    publication.encryptionType,
  ),
  RoomReconnectingEvent() ||
  RoomResumingEvent() ||
  RoomAttemptReconnectEvent() ||
  RoomReconnectedEvent() ||
  RoomDisconnectedEvent() ||
  RoomMovedEvent() ||
  RoomRecordingStatusChanged() ||
  LocalTrackPublishedEvent() ||
  LocalTrackSubscribedEvent() ||
  TrackSubscribedEvent() ||
  TrackSubscriptionExceptionEvent() ||
  TrackE2EEStateEvent() ||
  DataReceivedEvent() => true,
  _ => false,
};
