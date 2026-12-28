import 'package:flutter_test/flutter_test.dart';
import 'package:grchat_client/src/auth/auth_repository.dart';
import 'package:grchat_client/src/chat/home_state.dart';
import 'package:grchat_client/src/chat/models.dart';

void main() {
  Message row(int i, {String? text}) => Message(
    id: '$i',
    authorId: 'a',
    authorNick: 'author',
    dmId: 'dm',
    text: text ?? '$i',
    createdAt: DateTime.utc(2020).add(Duration(seconds: i)).toIso8601String(),
  );
  test(
    'a missed delete of the sweep anchor does not freeze the head',
    () async {
      final sweep = HistorySweep();
      final rows = List.generate(267, row);
      final fresh = rows.sublist(117)..last = row(266, text: 'head');
      sweep.replace(
        epoch: 1,
        previous: rows,
        before: 117,
        page: rows.sublist(67, 117),
        tail: fresh,
      );
      final asked = <String>[];
      final result = await sweep.advance(
        epoch: 1,
        previous: rows,
        cut: 117,
        fresh: fresh,
        current: () => true,
        read: (id) async {
          asked.add(id);
          if (id == '67') throw GrchatException('NOT_FOUND');
          return [rows[66], ...rows.getRange(68, 117)];
        },
      );
      expect(asked, ['67', '117']);
      expect(result!.rows.map((m) => m.id), isNot(contains('67')));
      expect(result.rows.last.text, 'head');
      expect(sweep.anchor(1, result.rows, 116), 66);
      // A changed scope must not issue another read or install any rows.
      expect(
        await sweep.advance(
          epoch: 1,
          previous: result.rows,
          cut: 116,
          fresh: fresh,
          current: () => false,
          read: (id) async {
            asked.add(id);
            throw GrchatException('NOT_FOUND');
          },
        ),
        isNull,
      );
      expect(asked.last, '66');
      expect(asked, hasLength(3));
    },
  );
  test('lost edits outside the latest three pages converge without resetting the selection', () {
    final sweep = HistorySweep();
    var rows = List.generate(267, row);
    final server = List.generate(267, (i) => row(i, text: 'new-$i'))
      ..removeAt(20);
    for (final expected in [117, 67, 16]) {
      final cut = rows.indexWhere((m) => m.id == '117');
      final anchor = sweep.anchor(1, rows, cut);
      expect(rows[anchor].id, '$expected');
      final end = server.indexWhere((m) => m.id == rows[anchor].id);
      final page = server.sublist((end - 50).clamp(0, end), end);
      final fixed = sweep.replace(
        epoch: 1,
        previous: rows,
        before: anchor,
        page: page,
        tail: [
          ...rows.getRange(anchor, cut),
          ...server.skip(server.length - 150),
        ],
      );
      rows = fixed.rows;
      expect(rows.map((m) => m.id).toSet().length, rows.length);
      expect(sweep.anchor(2, rows, cut), cut);
      if (expected == 16) expect(fixed.hasMore, isFalse);
    }
    expect(rows.map((m) => m.text), server.map((m) => m.text));
  });
}
