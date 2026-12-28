import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:grchat_client/src/app/file_activity.dart';
import 'package:grchat_client/src/app/theme.dart';
import 'package:grchat_client/src/call/media_session.dart';
import 'package:grchat_client/src/chat/file_api.dart';
import 'package:grchat_client/src/secure/secure_media.dart';
import 'package:grchat_client/src/secure/secure_media_widgets.dart';
import 'package:grchat_client/src/secure/secure_voice.dart';
import 'package:record/record.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Recorder implements AudioRecorder {
  final pcm = StreamController<Uint8List>();
  late RecordConfig config;
  bool disposed = false;
  bool cancelled = false;
  bool stopped = false;
  @override
  Future<bool> hasPermission({bool request = true}) async => true;
  @override
  Stream<RecordStop> onStopped() => events.stream;
  final events = StreamController<RecordStop>(onCancel: () async {});
  @override
  Future<Stream<Uint8List>> startStream(RecordConfig config) async {
    this.config = config;
    return pcm.stream;
  }

  @override
  Future<String?> stop() async {
    stopped = true;
    await pcm.close();
    return null;
  }

  @override
  Future<void> cancel() async {
    cancelled = true;
    await pcm.close();
  }

  @override
  Future<void> dispose() async {
    disposed = true;
    await events.close();
  }

  @override
  dynamic noSuchMethod(Invocation i) =>
      throw StateError('Unexpected recorder operation');
}

void main() {
  test('PCM is bounded, framed as mono WAV, and its owned view is wiped', () {
    final buffer = PrivateVoiceBuffer();
    expect(buffer.append(Uint8List(25000)), isFalse);
    expect(buffer.append(Uint8List(5760000)), isTrue);
    expect(buffer.durationMs, 60000);
    final wav = buffer.finish();
    expect(String.fromCharCodes(wav.take(4)), 'RIFF');
    expect(
      ByteData.sublistView(wav).getUint32(40, Endian.little),
      wav.length - 44,
    );
    expect(ByteData.sublistView(wav).getUint32(24, Endian.little), 48000);
    buffer.clear();
    expect(wav.every((i) => i == 0), isTrue);
    expect(() => buffer.append(Uint8List(1)), throwsStateError);
  });

  test('truncated PCM cannot enter a draft', () {
    for (final n in [0, 100, 24001]) {
      final buffer = PrivateVoiceBuffer()..append(Uint8List(n));
      expect(buffer.finish, throwsFormatException);
      buffer.clear();
    }
  });

  for (final outcome in ['review', 'cancel', 'revoked']) {
    testWidgets('synthetic voice take releases coordinator on $outcome', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({});
      final recorder = _Recorder();
      final app = ProviderContainer();
      addTearDown(app.dispose);
      bool current = true;
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: app,
          child: MaterialApp(theme: grchatDark, home: const Scaffold()),
        ),
      );
      final modal = showDialog<Uint8List>(
        context: tester.element(find.byType(Scaffold)),
        builder: (_) => SecureVoiceDialog(
          current: () => current,
          createRecorder: () => recorder,
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      final coordinator = app.read(mediaCoordinatorProvider.notifier);
      expect(coordinator.hasRecording, isTrue);
      expect(recorder.config.encoder, AudioEncoder.pcm16bits);
      final chunk = Uint8List(48000)..fillRange(0, 48000, 9);
      recorder.pcm.add(chunk);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(chunk.every((x) => x == 0), isTrue);
      if (outcome == 'revoked') {
        current = false;
        await tester.pump(const Duration(milliseconds: 300));
      } else {
        await tester.pump(const Duration(milliseconds: 300));
        if (outcome == 'review') {
          expect(
            tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
            isNotNull,
          );
        }
        await tester.tap(find.text(outcome == 'review' ? 'Готово' : 'Отмена'));
      }
      // StreamSubscription.cancel() can return an already completed Future
      // from the root zone when the recorder has closed the stream.
      for (
        var i = 0;
        i < 5 && find.byType(SecureVoiceDialog).evaluate().isNotEmpty;
        i++
      ) {
        await tester.runAsync(() async => Future<void>.delayed(Duration.zero));
        await tester.pumpAndSettle();
      }
      expect(
        find.byType(SecureVoiceDialog),
        findsNothing,
        reason:
            'modal still open, disposed=${recorder.disposed}, stopped=${recorder.stopped}, cancelled=${recorder.cancelled}',
      );
      final result = await modal;
      expect(recorder.disposed, isTrue);
      expect(coordinator.hasRecording, isFalse);
      if (outcome == 'review') {
        expect(recorder.stopped, isTrue);
        expect(result, hasLength(48044));
        expect(result!.last, 9);
        result.fillRange(0, result.length, 0);
      } else {
        expect(recorder.cancelled, isTrue);
        expect(result, isNull);
      }
    });
  }

  test('memory-only roundtrip encrypts a synthetic voice message', () async {
    final source = PrivateVoiceBuffer()
      ..append(Uint8List(48000)..fillRange(0, 48000, 7));
    final data = source.finish();
    final blocks = <int, String>{};
    final transfer = SecureMediaTransfer(
      group: 'pair',
      sender: 'sender',
      isCurrent: () => true,
      cancel: MediaTransferCancellation(),
      request: (method, args) async {
        final i = args['part'] as int;
        if (method == 'secure_blob_put') blocks[i] = args['payload'] as String;
        return {'type': method, 'part': i, 'payload': blocks[i]};
      },
    );
    late SecureAttachment item;
    await transfer.upload([SecureUpload.memory(data, 'voice.wav')], (
      media,
      queued,
    ) async {
      item = SecureAttachment.parse(media).single;
      queued();
    });
    expect(item.kind, SecureMediaKind.voice);
    expect(blocks.length, 2);
    final output = await transfer.download(item);
    expect(output, data);
    output.fillRange(0, output.length, 0);
    source.clear();
  });

  test('explicit export respects cancellation and never overwrites', () async {
    final dir = await Directory.systemTemp.createTemp('g321-voice-');
    final bytes = Uint8List.fromList([7, 8, 9]);
    try {
      var n = 0;
      await expectLater(
        exportSecureCopy(dir, 'voice.wav', bytes, () {
          expect(windowFiles.busy, isTrue);
          expect(windowFiles.current.visible, 0);
          return ++n < 3;
        }),
        throwsA(isA<MediaTransferCancelled>()),
      );
      expect(dir.listSync(), isEmpty);
      expect(windowFiles.busy, isFalse);
      await exportSecureCopy(dir, '../voice.wav', bytes, () => true);
      expect(windowFiles.busy, isFalse);
      await expectLater(
        exportSecureCopy(dir, 'voice.wav', Uint8List(1), () => true),
        throwsA(isA<PathExistsException>()),
      );
      expect((dir.listSync().single as File).readAsBytesSync(), bytes);
    } finally {
      await dir.delete(recursive: true);
    }
  });
}
