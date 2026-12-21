import 'package:flutter_test/flutter_test.dart';
import 'package:grchat_client/src/chat/history_rows.dart';
import 'package:grchat_client/src/chat/models.dart';

Message _message(
  int id, {
  String author = 'one',
  int? minute,
  bool call = false,
}) => Message(
  id: '$id',
  authorId: author,
  authorNick: author,
  channelId: 'room',
  text: 'message $id',
  createdAt: DateTime(2026, 12, 8, 9, minute ?? id).toIso8601String(),
  kind: call ? 'call' : 'text',
  call: call ? CallInfo(status: 'missed') : null,
);

List<Message> _flatten(HistoryRows rows) => [
  for (int i = rows.older.length - 1; i >= 0; i--) ...rows.older[i].messages,
  for (int i = 0; i < rows.current.length; i++) ...rows.current[i].messages,
];

void main() {
  test(
    '12,000 messages in 50-row prepends preserve order and existing chunks',
    () {
      final all = List.generate(12000, _message);
      final rows = HistoryRows()..update(all.sublist(11950));
      final start = rows.current[0];
      for (var first = 11900; first >= 0; first -= 50) {
        final previous = rows.older.length == 0 ? null : rows.older[0];
        rows.update(all.sublist(first));
        expect(rows.current[0], same(start));
        if (previous != null) expect(rows.older[0], same(previous));
      }
      expect(_flatten(rows), all);
      final days = <DateTime>[];
      for (final side in [rows.older, rows.current]) {
        for (var i = 0; i < side.length; i++) {
          final row = side[i];
          expect(row.messages.length, inInclusiveRange(1, 12));
          expect(side.indexOf(row.anchorId), i);
          if (rows.startsDay(side, i)) days.add(row.day!);
        }
      }
      expect(days.length, days.toSet().length);
      expect(
        days.length,
        all.map((m) => m.createdAt.substring(0, 10)).toSet().length,
      );
    },
  );

  test('author, gap, day, and call records break runs in either direction', () {
    final data = [
      _message(0),
      _message(1, minute: 5),
      _message(2, minute: 11),
      _message(3, author: 'two', minute: 12),
      _message(4, call: true, minute: 13),
      _message(5, minute: 14),
      _message(6, minute: 899),
      _message(7, minute: 900),
    ];
    for (final reverse in [false, true]) {
      final rows = HistoryRows();
      if (reverse) rows.update([_message(8)]);
      rows.update([...data, if (reverse) _initial(rows)]);
      final side = reverse ? rows.older : rows.current;
      final sizes = List.generate(side.length, (i) => side[i].messages.length);
      expect(reverse ? sizes.reversed : sizes, [2, 1, 1, 1, 1, 1, 1]);
      expect(_flatten(rows).take(data.length), data);
    }
  });

  test('adjacent forwards never share a bubble with comments across pages', () {
    Message forwarded(int i) =>
        _message(i).withAction(const MessageActionState(forwarded: true));
    final messages = [
      _message(0),
      forwarded(1),
      forwarded(2),
      _message(3),
      _message(4),
      forwarded(5),
      forwarded(6),
      _message(7),
    ];
    final rows = HistoryRows()..update(messages.sublist(5, 6));
    rows.update(messages.sublist(5));
    rows.update(messages.sublist(2));
    rows.update(messages.sublist(1));
    rows.update(messages);
    expect(_flatten(rows), messages);
    expect(
      [
        for (final side in [rows.older, rows.current])
          for (var i = 0; i < side.length; i++)
            side[i].messages.map((m) => m.id).join(','),
      ],
      ['3,4', '2', '1', '0', '5', '6', '7'],
    );
  });

  test('edits between unchanged endpoints invalidate old grouped content', () {
    final initial = List.generate(40, _message);
    final rows = HistoryRows()..update(initial.sublist(20));
    rows.update(initial);
    final corrected = [...initial, _message(40)];
    corrected[7] = _message(7, author: 'edited');
    rows.update(corrected);
    expect(_flatten(rows), corrected);
    expect(rows.current[0].messages.first.id, '20');
    final deleted = [...corrected]..removeAt(20);
    rows.update(deleted);
    expect(_flatten(rows), deleted);
    expect(rows.current[0].messages.first.id, '21');
    final oldOnly = deleted.take(20).toList();
    rows.update(oldOnly);
    expect(rows.current.length, 0);
    expect(_flatten(rows), oldOnly);
    rows.update([...oldOnly, _message(41)]);
    expect(rows.current[0].messages.first.id, '41');
    rows.update(const []);
    expect(_flatten(rows), isEmpty);
  });

  test('append to a run reparses only the open edge and keeps its key', () {
    final initial = List.generate(14, _message);
    final rows = HistoryRows()..update(initial);
    final first = rows.current[0];
    final secondKey = rows.current[1].anchorId;
    rows.update([...initial, _message(14)]);
    expect(rows.current[0], same(first));
    expect(rows.current[1].anchorId, secondKey);
    expect(rows.current[1].messages.length, 3);
  });
}

Message _initial(HistoryRows rows) => rows.current[0].messages.single;
