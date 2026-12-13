import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:grchat_client/src/app/theme.dart';
import 'package:grchat_client/src/chat/file_api.dart';
import 'package:grchat_client/src/chat/models.dart';
import 'package:grchat_client/src/chat/widgets/attachment_save.dart';
import 'package:grchat_client/src/chat/widgets/message_list.dart';

Attachment _document(String name, int size) => Attachment(
  fileId: 'sample',
  filename: name,
  sizeBytes: size,
  mime: 'application/pdf',
);

void main() {
  test('Windows names keep only the leaf and reject reserved names', () {
    expect(attachmentBasename(r'..\..\CON.pdf'), '_CON.pdf');
    expect(attachmentBasename('a/b/file:stream.pdf.'), 'file_stream.pdf');
    expect(attachmentBasename('..'), 'attachment');
  });

  test('exclusive save leaves existing file intact and cancellation discards partial copy', () async {
    final directory = await Directory.systemTemp.createTemp(
      'grchat-attachment-',
    );
    addTearDown(() => directory.delete(recursive: true));
    final data = Uint8List(200000)..last = 42;
    final source = await File.fromUri(directory.uri.resolve('source'))
        .writeAsBytes(data);
    final existing = await File.fromUri(directory.uri.resolve('notes.pdf'))
        .writeAsString('keep');
    final attachment = _document('notes.pdf', data.length);
    final result = await saveNewAttachment(
      directory,
      attachment,
      source,
      MediaTransferCancellation(),
    );
    expect(result.uri.pathSegments.last, 'notes (1).pdf');
    expect(await existing.readAsString(), 'keep');
    expect(await result.length(), data.length);
    expect((await result.readAsBytes()).last, 42);
    final cancellation = MediaTransferCancellation();
    await expectLater(
      saveNewAttachment(
        directory,
        attachment,
        source,
        cancellation,
        onProgress: (_) => cancellation.cancel(),
      ),
      throwsA(isA<MediaTransferCancelled>()),
    );
    await expectLater(
      saveNewAttachment(
        directory,
        _document('bad.pdf', 1),
        source,
        MediaTransferCancellation(),
      ),
      throwsA(isA<FileSystemException>()),
    );
    expect(await directory.list().length, 3);
  });

  testWidgets('a small document card keeps the save action reachable', (
    tester,
  ) async {
    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          theme: grchatDark,
          home: Scaffold(
            body: SizedBox(
              width: 145,
              child: AttachmentView(
                attachment: _document(
                  'Пример длинного имени документа.pdf',
                  8192,
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('save.sample')).hitTestable(),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });
}
