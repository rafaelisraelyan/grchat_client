import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:grchat_client/src/app/providers.dart';
import 'package:grchat_client/src/auth/auth_repository.dart';
import 'package:grchat_client/src/media/media_playback.dart';
import 'package:grchat_client/src/transport/grchat_connection.dart';
import 'package:video_player/video_player.dart';

int nativePlayerId(VideoPlayerController controller) => controller.playerId;

typedef MomentTestJson = Map<String, dynamic>;

class MomentVideoPeer extends GrchatConnection {
  MomentVideoPeer(this.data);
  final Uint8List data;
  bool allowed = true, supported = true;
  int chunks = 0, checks = 0;
  final events = StreamController<MomentTestJson>.broadcast(sync: true);

  ProviderContainer scope({MediaPlayback? decoder}) {
    final app = ProviderContainer(
      overrides: [
        connectionProvider.overrideWithValue(this),
        if (decoder != null) mediaPlaybackProvider.overrideWith(() => decoder),
      ],
    );
    app
        .read(sessionProvider.notifier)
        .set(Session(userId: 'fixture', nick: 'Viewer', token: 'synthetic'));
    return app;
  }

  MomentTestJson get item => {
    'id': 'temporary',
    'author_id': 'author',
    'nick': 'Author',
    'mine': false,
    'kind': 'story',
    'text': '',
    'audience': 'friends',
    'version': 1,
    'hours': 1,
    'created_at': '2026-01-01T10:00:00Z',
    'expires_at': '2026-01-01T11:00:00Z',
    'expires_in_ms': 3500000,
    'size_bytes': data.length,
    'mime': 'video/mp4',
    'sha256': sha256.convert(data).toString(),
  };

  void revoke() {
    allowed = false;
    events.add({'type': 'moments_changed', 'privacy': true});
  }

  @override
  int get socketGeneration => 1;
  @override
  Stream<MomentTestJson> get pushes => events.stream;
  @override
  Future<MomentTestJson> request(
    String type, {
    String? reqId,
    MomentTestJson fields = const {},
  }) async {
    if (type == 'ping') {
      return {'type': 'pong', if (supported) 'social_moments_v': 1};
    }
    if (!supported || fields['session_token'] != 'synthetic') {
      throw StateError('Unexpected operation');
    }
    if (type == 'moment_page') {
      return {
        'type': 'moment_page_ok',
        'items': [if (allowed) item],
      };
    }
    if (type == 'moment_get') checks++;
    if (!allowed || fields['id'] != 'temporary' || fields['version'] != 1) {
      return {'type': 'error', 'code': 'NOT_FOUND'};
    }
    if (type == 'moment_get') return {'type': 'moment_get_ok', 'item': item};
    if (type == 'moment_read') {
      final index = fields['index'] as int;
      chunks++;
      return {
        'type': 'moment_read_ok',
        'expires_in_ms': 3500000,
        'index': index,
        'data': base64Encode(
          data.sublist(
            index * 24576,
            ((index + 1) * 24576).clamp(0, data.length),
          ),
        ),
      };
    }
    throw StateError('No ordinary attachment calls allowed');
  }

  @override
  Future<void> dispose() async {
    await events.close();
    await super.dispose();
  }
}
