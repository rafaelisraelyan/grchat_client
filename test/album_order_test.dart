import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:grchat_client/src/app/theme.dart';
import 'package:grchat_client/src/chat/widgets/album_order.dart';

void main() {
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
        await tap(find.byKey(const ValueKey('album.move.0.1')));
        await tap(find.text('Отмена'));
        expect(result, isNull);
        await tap(find.text('Open'));
        await tap(find.byKey(const ValueKey('album.move.1.-1')));
        await tap(find.byKey(const ValueKey('album.apply')));
        expect(result, [1, 0, 2]);
        expect(t.takeException(), isNull);
      },
    );
  }
}
