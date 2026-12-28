import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:grchat_client/src/app/theme.dart';
import 'package:grchat_client/src/chat/widgets/album_order.dart';

void main() {
  testWidgets('reopening an album reads a replaced file at the same path', (
    t,
  ) async {
    final dir = Directory.systemTemp.createTempSync('grchat-album-');
    addTearDown(() => dir.deleteSync(recursive: true));
    final file = File('${dir.path}/selection.png');
    Future<ui.Image> preview(String source) async {
      File(source).copySync(file.path);
      await t.pumpWidget(
        MaterialApp(
          theme: grchatLight,
          home: AlbumOrderDialog(
            key: ValueKey(source),
            files: [
              (name: 'selection.png', path: file.path),
              (name: 'b.mp4', path: null),
            ],
            confirm: 'Готово',
          ),
        ),
      );
      // Pump the stream listener between real file/decode events.
      ui.Image? image;
      for (var attempt = 0; attempt < 100 && image == null; attempt++) {
        await t.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await t.pump();
        image = t.widget<RawImage>(find.byType(RawImage)).image?.clone();
      }
      expect(image, isNotNull);
      await t.pumpWidget(const SizedBox.shrink());
      addTearDown(image!.dispose);
      return image;
    }

    final icon = await preview('assets/logo-icon.png');
    expect((await preview('assets/logo-full.png')).isCloneOf(icon), isFalse);
  });

  for (final compact in [true, false]) {
    testWidgets(
      'album order is transactional and stable for duplicate names compact=$compact',
      (t) async {
        t.view.devicePixelRatio = 1;
        t.view.physicalSize = compact
            ? const Size(320, 600)
            : const Size(1024, 768);
        addTearDown(t.view.resetPhysicalSize);
        addTearDown(t.view.resetDevicePixelRatio);
        List<int>? result;
        await t.pumpWidget(
          MaterialApp(
            theme: compact ? grchatDark : grchatLight,
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context)
                  .copyWith(textScaler: TextScaler.linear(compact ? 2 : 1)),
              child: child!,
            ),
            home: Scaffold(
              body: Builder(
                builder: (context) => TextButton(
                  onPressed: () async {
                    result = await showDialog<List<int>>(
                      context: context,
                      builder: (_) => const AlbumOrderDialog(
                        files: [
                          (
                            name: 'Одинаковое имя длинного вложения.jpg',
                            path: null,
                          ),
                          (
                            name: 'Одинаковое имя длинного вложения.jpg',
                            path: null,
                          ),
                          (name: 'Видео.mp4', path: null),
                        ],
                        confirm: 'Отправить',
                      ),
                    );
                  },
                  child: const Text('Open'),
                ),
              ),
            ),
          ),
        );
        Future<void> tap(Finder f) async {
          await t.ensureVisible(f);
          await t.pumpAndSettle();
          await t.tap(f);
          await t.pumpAndSettle();
        }

        await tap(find.text('Open'));
        for (final action in [
          find.byType(FilledButton),
          find.byType(TextButton).last,
        ]) {
          expect(t.getSize(action).height, greaterThanOrEqualTo(44));
        }
        await tap(find.byKey(const ValueKey('album.move.0.1')));
        await tap(find.text('Отмена'));
        expect(result, isNull);
        await tap(find.text('Open'));
        await tap(find.byKey(const ValueKey('album.move.1.-1')));
        await tap(find.byKey(const ValueKey('album.apply')));
        expect(result, [1, 0, 2]);
        if (!compact) {
          await tap(find.text('Open'));
          final first = find.byType(ReorderableDragStartListener).first;
          final last = find.byType(ReorderableDragStartListener).last;
          await t.timedDrag(
            first,
            t.getCenter(last) - t.getCenter(first) + const Offset(0, 40),
            const Duration(milliseconds: 550),
          );
          await t.pumpAndSettle();
          await tap(find.byKey(const ValueKey('album.apply')));
          expect(result, [1, 2, 0]);
        }
        expect(t.takeException(), isNull);
      },
    );
  }
}
