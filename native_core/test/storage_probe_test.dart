import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'storage_profile.dart';

void main() {
  test('ordinary history projection and decoded-page preparation', () async {
    expect(Platform.isWindows, isTrue);
    final summaries = await sampleRows();
    expect(summaries.map((s) => s['rows']), [100, 1000, 5000, 10000]);
    for (final sample in summaries) {
      stdout.writeln(jsonEncode(sample));
    }
  }, timeout: const Timeout(Duration(minutes: 4)));
}
