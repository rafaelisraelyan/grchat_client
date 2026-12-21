import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:grchat_client/src/app/theme.dart';
import 'package:grchat_client/src/secure/secure_dm.dart';
import 'package:grchat_client/src/secure/secure_media_widgets.dart';

void main() {
  testWidgets('Archived albums have no active downloads at 280 dp and 150%', (
    tester,
  ) async {
    final message = SecureText(
      mine: false,
      text: 'Album',
      id: 'device/operation',
      media: {
        'v': 1,
        'files': [
          for (var index = 0; index < 5; index++)
            {
              'id': '00000000-0000-4000-8000-00000000000$index',
              'name': "${'очень длинное имя документа ' * 4}.pdf",
              'size': 456,
              'kind': 'document',
              'key': base64Encode(Uint8List(32)),
            },
        ],
      },
    );
    for (final preset in GrchatTheme.values) {
      await tester.pumpWidget(
        MaterialApp(
          theme: preset == GrchatTheme.light ? grchatLight : preset.darkTheme,
          home: Scaffold(
            body: MediaQuery(
              data: const MediaQueryData(textScaler: TextScaler.linear(1.5)),
              child: SingleChildScrollView(
                child: SizedBox(
                  width: 280,
                  child: DecoratedBox(
                    decoration: const BoxDecoration(color: Colors.blueGrey),
                    child: SecureMediaGallery(dm: null, message: message),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      expect(tester.takeException(), isNull);
      expect(find.text('Файл недоступен в архиве'), findsNWidgets(5));
      expect(
        tester
            .widgetList<ListTile>(find.byType(ListTile))
            .every((tile) => !tile.enabled),
        isTrue,
      );
    }
  });
}
