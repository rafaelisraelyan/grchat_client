import 'dart:async';
import 'dart:convert';
import 'dart:io';

// PlatformFile exposes XFile through the existing file picker dependency.
// ignore: depend_on_referenced_packages
import 'package:cross_file/cross_file.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:grchat_client/src/app/providers.dart';
import 'package:grchat_client/src/app/theme.dart';
import 'package:grchat_client/src/auth/auth_repository.dart';
import 'package:grchat_client/src/chat/home_state.dart';
import 'package:grchat_client/src/chat/models.dart';
import 'package:grchat_client/src/chat/widgets/chat_view.dart';
import 'package:grchat_client/src/transport/grchat_connection.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'find_action_hint.dart';

class _PickedBytes extends XFile {
  _PickedBytes()
    : super.fromData(
        Uint8List.fromList(utf8.encode('fixture')),
        name: 'note.txt',
      );

  int reads = 0;
  String content = 'fixture';
  Completer<void>? release;

  @override
  Stream<Uint8List> openRead([int? start, int? end]) async* {
    reads++;
    if (reads > 1) await release?.future;
    yield Uint8List.fromList(utf8.encode(content));
  }
}

final class _LocalFile extends PlatformFile {
  _LocalFile(this.xFile, {this.path, this.name = 'note.txt'});

  @override
  final _PickedBytes xFile;

  @override
  final String? path;

  @override
  final String name;

  @override
  Uri get uri => Uri.parse('memory:$name');

  @override
  Future<int?> length() => xFile.length();

  @override
  int? lengthSync() => 7;

  @override
  Future<Uint8List> readAsBytes() => xFile.readAsBytes();

  @override
  Stream<Uint8List> readAsByteStream() => xFile.openRead();
}

class _FilePicker extends FilePickerPlatform {
  PlatformFile? next;

  List<PlatformFile> files = [];
  @override
  Future<List<PlatformFile>> pickFiles({
    String? dialogTitle,
    String? initialDirectory,
    FileType type = FileType.any,
    List<String>? allowedExtensions,
    Function(FilePickerStatus)? onFileLoading,
    int compressionQuality = 0,
    AndroidOptions androidOptions = const AndroidOptions(),
    DarwinOptions darwinOptions = const DarwinOptions(),
    WindowsOptions windowsOptions = const WindowsOptions(),
    LinuxOptions linuxOptions = const LinuxOptions(),
    WebOptions webOptions = const WebOptions(),
  }) async => files;
  @override
  Future<PlatformFile?> pickFile({
    String? dialogTitle,
    String? initialDirectory,
    FileType type = FileType.any,
    List<String>? allowedExtensions,
    Function(FilePickerStatus)? onFileLoading,
    int compressionQuality = 0,
    AndroidOptions androidOptions = const AndroidOptions(),
    DarwinOptions darwinOptions = const DarwinOptions(),
    WindowsOptions windowsOptions = const WindowsOptions(),
    LinuxOptions linuxOptions = const LinuxOptions(),
    WebOptions webOptions = const WebOptions(),
  }) async => next;
}

class _Author extends SessionState {
  @override
  Session? build() => Session(userId: 'owner', nick: 'Автор', token: 'fixture');
}

class _Home extends HomeState {
  static HomeData feed(String id, String role) => HomeData(
    scope: ChannelScope(
      null,
      Channel(
        id: id,
        name: id == 'news' ? 'Новости' : 'Другое',
        type: 'broadcast',
        role: role,
      ),
    ),
    loading: false,
  );

  @override
  HomeData build() => feed('news', 'owner');

  void select(String id, {String role = 'owner'}) => state = feed(id, role);
}

class _PublicationWire extends GrchatConnection {
  final commands = <String>[];
  final offers = <Map<String, dynamic>>[];
  final committed = <Map<String, dynamic>>[];
  bool failNextCommit = false;
  bool loseNextCommitReply = false;

  @override
  Future<Map<String, dynamic>> request(
    String type, {
    String? reqId,
    Map<String, dynamic> fields = const {},
  }) async {
    if (type == 'ping') return {'type': 'pong'};
    commands.add(type);
    switch (type) {
      case 'file_offer':
        offers.add(fields);
        return {'type': 'file_accepted', 'file_id': 'file-${offers.length}'};
      case 'file_chunk':
        expect(fields['data'], base64Encode(utf8.encode('fixture')));
        return {'type': 'ok'};
      case 'file_commit':
        if (failNextCommit) {
          failNextCommit = false;
          return {'type': 'error', 'code': 'QUOTA_EXCEEDED'};
        }
        committed.add(fields);
        if (loseNextCommitReply) {
          loseNextCommitReply = false;
          throw TimeoutException('No confirmation received');
        }
        return {'type': 'ok'};
      case 'file_abort':
        return {'type': 'ok'};
      default:
        fail('Unexpected publication request: $type');
    }
  }
}

Future<_Home> _show(
  WidgetTester tester,
  _PublicationWire connection, {
  bool multi = false,
}) async {
  addTearDown(connection.dispose);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        connectionProvider.overrideWithValue(connection),
        if (multi)
          messageFeaturesProvider.overrideWith(
            (ref) async => {'multi_attachment_v', 'caption_side_v'},
          ),
        sessionProvider.overrideWith(_Author.new),
        homeStateProvider.overrideWith(_Home.new),
      ],
      child: MaterialApp(
        theme: grchatDark,
        home: Scaffold(
          body: ChatView(onToggleMembers: () {}, onInvite: () {}),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return ProviderScope.containerOf(tester.element(find.byType(ChatView)))
          .read(homeStateProvider.notifier)
      as _Home;
}

Future<void> _ctrlEnter(WidgetTester tester) async {
  await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
  await tester.sendKeyEvent(LogicalKeyboardKey.enter);
  await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
  await tester.pumpAndSettle();
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  _FilePicker usePicker() {
    final original = FilePickerPlatform.instance;
    final picker = _FilePicker();
    FilePickerPlatform.instance = picker;
    addTearDown(() => FilePickerPlatform.instance = original);
    return picker;
  }

  testWidgets(
    'channel album keeps draft and flat order when removing moved cover',
    (tester) async {
      final picker = usePicker();
      final wire = _PublicationWire();
      picker.files = [
        for (final name in ['a.txt', 'b.txt', 'c.txt'])
          _LocalFile(_PickedBytes(), name: name),
      ];
      await _show(tester, wire, multi: true);
      Future<void> tap(Finder f) async {
        await tester.tap(f);
        await tester.pumpAndSettle();
      }

      await tester.enterText(find.byType(TextField).last, 'Описание');
      await tap(findActionHint('Прикрепить'));
      await tap(find.byTooltip('Порядок вложений'));
      await tap(find.byKey(const ValueKey('album.move.1.-1')));
      await tap(find.byKey(const ValueKey('album.apply')));
      expect(find.text('b.txt'), findsOneWidget);
      await tap(find.text('+2 ▾'));
      await tap(find.text('b.txt').last);
      expect(find.text('a.txt'), findsOneWidget);
      expect(find.text('+1 ▾'), findsOneWidget);
      expect(find.text('Описание'), findsOneWidget);
      expect(wire.offers, isEmpty);
    },
  );

  testWidgets('FIX-11 a missing local document leaves staging intact', (
    tester,
  ) async {
    final picker = usePicker();
    final wire = _PublicationWire();
    final folder = Directory.systemTemp.createTempSync('atlas31-document-');
    addTearDown(folder.deleteSync);
    picker.next = _LocalFile(
      _PickedBytes(),
      path: '${folder.path}${Platform.pathSeparator}note.txt',
    );
    await _show(tester, wire);
    await tester.tap(findActionHint('Прикрепить'));
    await tester.pumpAndSettle();
    await tester.runAsync(() async {
      await tester.tap(findActionHint('Открыть документ'));
      await Future<void>.delayed(const Duration(milliseconds: 100));
    });
    await tester.pumpAndSettle();
    expect(find.text('Не удалось открыть документ.'), findsOneWidget);
    expect(find.text('note.txt'), findsOneWidget);
    expect(wire.commands, isEmpty);
  }, skip: !Platform.isWindows);

  testWidgets(
    'FIX-10 stages and previews without upload and publishes directly',
    (tester) async {
      final picker = usePicker();
      final wire = _PublicationWire()..failNextCommit = true;
      final file = _PickedBytes();
      picker.next = _LocalFile(file);
      final home = await _show(tester, wire);

      await tester.enterText(find.byType(TextField), 'Материалы экспедиции');
      await tester.tap(findActionHint('Прикрепить'));
      await tester.pumpAndSettle();
      expect(find.text('note.txt'), findsOneWidget);
      expect(file.reads, 1);
      expect(wire.commands, isEmpty);

      home.select('other');
      await tester.pumpAndSettle();
      expect(find.text('note.txt'), findsNothing);
      home.select('news');
      await tester.pumpAndSettle();
      expect(find.text('note.txt'), findsOneWidget);
      expect(find.text('Материалы экспедиции'), findsOneWidget);

      picker.next = null;
      await tester.tap(findActionHint('Заменить вложение'));
      await tester.pumpAndSettle();
      expect(find.text('note.txt'), findsOneWidget);

      await tester.tap(findActionHint('Действия публикации'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Предпросмотр'));
      await tester.pumpAndSettle();
      expect(find.text('Канал: # Новости'), findsOneWidget);
      expect(find.text('note.txt'), findsWidgets);
      expect(find.text('Материалы экспедиции'), findsWidgets);
      await tester.tap(find.text('Вернуться к черновику'));
      await tester.pumpAndSettle();
      expect(file.reads, 1);
      expect(wire.commands, isEmpty);

      await tester.tap(find.byType(TextField));
      await _ctrlEnter(tester);
      expect(find.text('Предпросмотр публикации'), findsNothing);
      expect(wire.commands, [
        'file_offer',
        'file_chunk',
        'file_commit',
        'file_abort',
      ]);
      expect(wire.committed, isEmpty);
      expect(find.text('note.txt'), findsOneWidget);
      expect(find.text('Материалы экспедиции'), findsOneWidget);

      await tester.tap(find.text('Опубликовать'));
      await tester.pumpAndSettle();
      expect(wire.committed.single['text'], 'Материалы экспедиции');
      expect(
        wire.offers.map((offer) => offer['channel_id']),
        everyElement('news'),
      );
      expect(
        wire.offers.map((offer) => offer['filename']),
        everyElement('note.txt'),
      );
      expect(find.text('note.txt'), findsNothing);
      expect(find.text('Материалы экспедиции'), findsNothing);
      expect(file.reads, 3);
    },
  );

  testWidgets(
    'PUB-01 role loss during file read blocks upload and preserves draft',
    (tester) async {
      final picker = usePicker();
      final wire = _PublicationWire();
      final file = _PickedBytes()..release = Completer<void>();
      picker.next = _LocalFile(file);
      final home = await _show(tester, wire);
      await tester.tap(findActionHint('Прикрепить'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Опубликовать'));
      await tester.pump();
      expect(file.reads, 2);
      expect(wire.commands, isEmpty);

      home.select('news', role: 'member');
      await tester.pump();
      file.release!.complete();
      await tester.pumpAndSettle();
      expect(find.text('Опубликовать'), findsNothing);
      expect(wire.commands, isEmpty);

      home.select('news');
      await tester.pumpAndSettle();
      expect(find.text('note.txt'), findsOneWidget);
      expect(wire.commands, isEmpty);
    },
  );

  testWidgets('PUB-01 edited bytes after preview require reselection', (
    tester,
  ) async {
    final picker = usePicker();
    final wire = _PublicationWire();
    final file = _PickedBytes();
    picker.next = _LocalFile(file);
    await _show(tester, wire);
    await tester.tap(findActionHint('Прикрепить'));
    await tester.pumpAndSettle();
    expect(file.reads, 1);

    file.content = 'mutated';
    await tester.tap(find.text('Опубликовать'));
    await tester.pumpAndSettle();
    expect(wire.commands, isEmpty);
    expect(find.text('note.txt'), findsOneWidget);
    expect(
      find.text('Файл изменился после выбора. Выберите его заново.'),
      findsOneWidget,
    );
    expect(
      tester
          .widget<TextButton>(find.widgetWithText(TextButton, 'Опубликовать'))
          .onPressed,
      isNull,
    );
  });

  testWidgets(
    'PUB-01 missing receipt leaves the draft and asks to check the feed',
    (tester) async {
      final picker = usePicker();
      final wire = _PublicationWire()..loseNextCommitReply = true;
      picker.next = _LocalFile(_PickedBytes());
      await _show(tester, wire);
      await tester.tap(findActionHint('Прикрепить'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Опубликовать'));
      await tester.pumpAndSettle();
      expect(wire.committed, hasLength(1));
      expect(wire.offers, hasLength(1));
      expect(find.text('note.txt'), findsOneWidget);
      expect(
        find.text('Подтверждение не получено. Проверьте ленту перед повтором.'),
        findsOneWidget,
      );
    },
  );
}
