import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:grchat_client/src/app/providers.dart';
import 'package:grchat_client/src/app/theme.dart';
import 'package:grchat_client/src/auth/auth_repository.dart';
import 'package:grchat_client/src/auth/captcha_dialog.dart';
import 'package:grchat_client/src/settings/account_panel.dart';
import 'package:grchat_client/src/settings/account_photo.dart';
import 'package:grchat_client/src/transport/grchat_connection.dart';

class _Server extends GrchatConnection {
  final requests = <Map<String, dynamic>>[];
  final events = StreamController<Map<String, dynamic>>.broadcast();
  var pageRequests = 0;
  var generation = 1;
  @override
  int get socketGeneration => generation;
  @override
  Stream<Map<String, dynamic>> get pushes => events.stream;

  @override
  Future<Map<String, dynamic>> request(
    String type, {
    String? reqId,
    Map<String, dynamic> fields = const {},
  }) async {
    requests.add(fields);
    final audio = fields['captcha_mode'] == 'audio';
    final more = fields['cursor'] == 'before';
    if (type == 'session_list') pageRequests++;
    return switch (type) {
      'password_forgot' when fields['captcha_answer'] == null => {
        'type': 'error',
        'code': 'CAPTCHA_REQUIRED',
        'captcha_id': audio ? 'new' : 'old',
        if (audio) 'captcha_wav': 'audio' else 'captcha_png': 'image',
        'captcha_accessible_v': 1,
      },
      'password_forgot' => {'type': 'forgot_ok'},
      'account_get' => {
        'type': 'account_get_ok',
        'display_name': 'Исходное имя',
        'avatar': '',
        'show_presence': false,
        'allow_social': false,
        'share_activity': false,
        'blocked': <String>[],
      },
      'session_list' => {
        'type': 'session_list_ok',
        'sessions': [
          {
            'session_id': more ? '9876543210' : '0123456789',
            'current': !more,
            'created_at': '2026-01-01T10:00:00Z',
          },
        ],
        if (!more) 'next_cursor': 'before',
      },
      _ => throw StateError('Unexpected request'),
    };
  }
}

void main() {
  test('audio replaces image on the same connection only', () async {
    final connection = _Server();
    final api = AuthRepository(connection);
    await api.forgot(
      email: 'account@example.invalid',
      challenge: (question) async {
        expect(question.canSwitch, isTrue);
        expect(question.retry, isFalse);
        return question.audio ? '0123456789' : CaptchaQuestion.switchMode;
      },
    );
    expect(connection.requests, hasLength(3));
    expect(connection.requests[1]['captcha_mode'], 'audio');
    expect(connection.requests[1].containsKey('captcha_answer'), isFalse);
    expect(connection.requests.last['captcha_id'], 'new');
    expect(connection.requests.last['captcha_answer'], '0123456789');
    await expectLater(
      api.forgot(
        email: 'account@example.invalid',
        challenge: (question) async {
          connection.generation++;
          return 'ABCDEF';
        },
      ),
      throwsA(
        isA<GrchatException>().having(
          (e) => e.code,
          'code',
          'CAPTCHA_DISCONNECTED',
        ),
      ),
    );
    expect(connection.requests, hasLength(4));
  });

  testWidgets('audio challenge accepts exactly ten digits from the keyboard', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(360, 560));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    String? answer;
    await tester.pumpWidget(
      MaterialApp(
        theme: grchatDark,
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () async {
                answer = await showDialog<String>(
                  context: context,
                  builder: (context) => MediaQuery(
                    data: MediaQuery.of(context)
                        .copyWith(textScaler: TextScaler.linear(1.5)),
                    child: const CaptchaDialog(
                      question: CaptchaQuestion(
                        payload: 'AA==',
                        audio: true,
                        canSwitch: true,
                        retry: true,
                      ),
                    ),
                  ),
                );
              },
              child: const Text('Начать'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Начать'));
    await tester.pumpAndSettle();
    expect(find.text('Прослушать'), findsOneWidget);
    expect(find.text('Ввести с картинки'), findsOneWidget);
    await tester.enterText(find.byType(TextField), '012345');
    await tester.pump();
    expect(
      tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
      isNull,
    );
    await tester.enterText(find.byType(TextField), '0123456789');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(answer, '0123456789');
    expect(tester.takeException(), isNull);
  });

  testWidgets('account photo is a 96px square and rejects oversized input', (
    tester,
  ) async {
    await tester.runAsync(() async {
      final recorder = ui.PictureRecorder();
      ui.Canvas(recorder).drawColor(Colors.blue, BlendMode.src);
      final picture = recorder.endRecording();
      final source = await picture.toImage(160, 120);
      final png = await source.toByteData(format: ui.ImageByteFormat.png);
      source.dispose();
      picture.dispose();
      final encoded = await encodeAccountPhoto(png!.buffer.asUint8List());
      final result = base64Decode(encoded);
      expect(result.length, lessThanOrEqualTo(40960));
      final header = ByteData.sublistView(result);
      expect(header.getUint32(16), 96);
      expect(header.getUint32(20), 96);
      await expectLater(
        encodeAccountPhoto(Uint8List(8388609)),
        throwsA(isA<GrchatException>()),
      );
    });
    expect(tester.takeException(), isNull);
  });

  testWidgets('next session page and live changes preserve an edited profile', (
    tester,
  ) async {
    final server = _Server();
    final api = AuthRepository(server)
      ..session = Session(
        userId: 'owner',
        nick: 'owner',
        token: 'synthetic',
        sessionId: '0123456789',
        profileV2: true,
      );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [authRepositoryProvider.overrideWithValue(api)],
        child: MaterialApp(
          theme: grchatLight,
          home: const Scaffold(
            body: SingleChildScrollView(child: AccountPanel()),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Изменить фото'), findsOneWidget);
    expect(find.text('Загрузить фото'), findsNothing);
    await tester.enterText(find.byType(TextField).first, 'Черновик');
    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pumpAndSettle();
    await tester.tap(find.text('Устройства и безопасность'));
    await tester.pumpAndSettle();
    final next = find.text('Ещё сеансы');
    await tester.ensureVisible(next);
    await tester.pumpAndSettle();
    await tester.tap(next);
    await tester.pumpAndSettle();
    expect(server.requests.last['cursor'], 'before');
    expect(find.text('Сеанс · 987654'), findsOneWidget);
    server.events.add({'type': 'sessions_changed'});
    server.events.add({'type': 'account_changed'});
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pumpAndSettle();
    expect(server.pageRequests, 4);
    await tester.ensureVisible(find.text('Профиль'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Профиль'));
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<TextField>(find.byKey(const ValueKey('profile.name')))
          .controller!
          .text,
      'Черновик',
    );
    await tester.pumpWidget(const SizedBox());
    await server.events.close();
    expect(tester.takeException(), isNull);
  });
}
