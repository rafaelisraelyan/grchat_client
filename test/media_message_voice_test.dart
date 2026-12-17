import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:grchat_client/src/app/theme.dart';
import 'package:grchat_client/src/chat/models.dart';
import 'package:grchat_client/src/chat/widgets/channel_feed.dart';
import 'package:grchat_client/src/chat/widgets/media_message_voice.dart';
import 'package:grchat_client/src/chat/widgets/message_list.dart';
import 'package:grchat_client/src/media/media_playback.dart';

import 'find_action_hint.dart';

Message _message(String id, {String kind = 'voice_message', int version = 1}) =>
    Message.fromJson({
      'message_id': id,
      'author_id': 'peer',
      'author_nick': 'Друг',
      'created_at': '2026-12-09T12:00:00Z',
      'kind': kind,
      'attachments': [
        {
          'file_id': 'file-$id',
          'filename': 'voice.m4a',
          'mime': 'audio/mp4',
          'size_bytes': 42,
        },
      ],
      'media': {
        'v': version,
        'kind': 'voice_message',
        'duration_ms': 8000,
        'waveform': [0, 72, 152, 72, 255, 0],
        'sha256': '0' * 64,
      },
    });

class _Playback extends MediaPlayback {
  final opened = <String>[];
  Duration? sought;

  @override
  MediaPlaybackState build() => const MediaPlaybackState();

  @override
  Future<void> toggle(Message message) async {
    if (state.id == message.id && state.phase == MediaPlaybackPhase.playing) {
      state = state.withChanges(phase: MediaPlaybackPhase.paused);
      return;
    }
    opened.add(message.id);
    state = MediaPlaybackState(
      id: message.id,
      phase: MediaPlaybackPhase.playing,
      position: const Duration(seconds: 2),
      duration: const Duration(seconds: 8),
    );
  }

  @override
  Future<void> seek(String id, Duration position) async {
    sought = position;
    state = state.withChanges(position: position);
  }

  @override
  Future<void> speed(String id, double rate) async {
    state = state.withChanges(rate: rate);
  }
}

void main() {
  test(
    'unknown media metadata preserves the attachment and broadcast kind',
    () {
      final message = _message('post', kind: 'post', version: 2);
      expect(message.isPost, isTrue);
      expect(message.media, isNull);
      expect(message.attachments.single.filename, 'voice.m4a');
    },
  );

  testWidgets('DM and broadcast share lazy playback, waveform seek and speed', (
    tester,
  ) async {
    final playback = _Playback();
    final direct = _message('dm');
    final post = _message('post', kind: 'post');
    await tester.pumpWidget(
      ProviderScope(
        overrides: [mediaPlaybackProvider.overrideWith(() => playback)],
        child: MaterialApp(
          theme: grchatLight,
          home: Scaffold(
            body: Column(
              children: [
                MessageGroup(messages: [direct], myId: 'local'),
                PostCard(message: post, canModerate: false),
              ],
            ),
          ),
        ),
      ),
    );
    expect(find.byType(VoiceMessageBubble), findsNWidgets(2));
    expect(playback.opened, isEmpty);
    expect(find.byType(Slider), findsNothing);
    final play = findActionHint('Воспроизвести голосовое сообщение');
    await tester.tap(play.first);
    await tester.pump();
    expect(playback.opened, ['dm']);
    expect(find.text('0:02 / 0:08'), findsOneWidget);
    expect(find.byType(Slider), findsOneWidget);
    await tester.tap(find.byType(Slider));
    await tester.pump();
    expect(playback.sought, const Duration(seconds: 4));
    await tester.tap(findActionHint('Скорость воспроизведения'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('1,5×'));
    await tester.pumpAndSettle();
    expect(find.text('1,5×'), findsOneWidget);
    await tester.tap(findActionHint('Приостановить голосовое сообщение'));
    await tester.pump();
    await tester.tap(play.last);
    await tester.pump();
    expect(playback.opened, ['dm', 'post']);
    expect(find.byType(Slider), findsOneWidget);
  });
}
