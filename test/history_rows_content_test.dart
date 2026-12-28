import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:grchat_client/src/chat/history_rows.dart';
import 'package:grchat_client/src/chat/models.dart';

Message _item(
  int i, {
  String? text,
  String? author,
  String? date,
  bool call = false,
  bool forwarded = false,
  String? quote,
}) => Message(
  id: '$i',
  channelId: 'room',
  authorId: author ?? (i ~/ 16).toString(),
  authorNick: 'author',
  text: text ?? 'body $i',
  createdAt: date ?? DateTime.utc(2026, 12, 1, 23, i).toIso8601String(),
  action: MessageActionState(
    forwarded: forwarded,
    quoteText: quote,
    replyTo: quote == null ? null : 'synthetic-source',
  ),
  kind: call ? 'call' : 'text',
  call: call ? CallInfo(status: 'missed') : null,
);

HistoryRows _fromSnapshot(List<Message> items, int pivot) => HistoryRows()
  ..update(items.sublist(pivot))
  ..update(items);

void _compare(HistoryRows actual, List<Message> items, int pivot) {
  final expected = _fromSnapshot(items, pivot);
  for (final (a, b) in [
    (actual.older, expected.older),
    (actual.current, expected.current),
  ]) {
    expect(a.length, b.length);
    for (var i = 0; i < a.length; i++) {
      expect(a[i].anchorId, b[i].anchorId);
      expect(a.indexOf(b[i].anchorId), i);
      expect(a[i].messages, b[i].messages);
      expect(a[i].day, b[i].day);
      expect(actual.startsDay(a, i), expected.startsDay(b, i));
    }
  }
}

void main() {
  test(
    'edited quote and reactions update both halves without stale content',
    () {
      final initial = List.generate(160, (i) => _item(i, quote: 'old'));
      final rows = _fromSnapshot(initial, 80);
      final firstOlder = rows.older[0];
      final firstCurrent = rows.current[0];
      final lastOlder = rows.older[rows.older.length - 1];
      final lastCurrent = rows.current[rows.current.length - 1];
      final changed = initial.toList();
      changed[79] = _item(79, text: 'revised');
      changed[80] = initial[80].withAction(
        const MessageActionState(unavailable: true),
      );
      rows.update(changed);
      _compare(rows, changed, 80);
      expect(rows.older[0], isNot(same(firstOlder)));
      expect(rows.current[0], isNot(same(firstCurrent)));
      expect(rows.older[rows.older.length - 1], same(lastOlder));
      expect(rows.current[rows.current.length - 1], same(lastCurrent));
      expect(rows.older[0].messages.last.action.quoteText, isNull);
      expect(rows.current[0].messages.first.action.quoteText, isNull);
      expect(rows.current[0].messages.first.action.unavailable, isTrue);
      final before = rows.current[0];
      rows.update(List.of(changed));
      expect(rows.current[0], same(before));
      rows.update(const []);
      expect(rows.older.length + rows.current.length, 0);
      expect(rows.current.indexOf(firstCurrent.anchorId), isNull);
    },
  );

  test(
    'same count with changed grouping inputs never reuses an obsolete group',
    () {
      final initial = List.generate(160, _item);
      final rows = _fromSnapshot(initial, 80);
      for (final index in [0, 7, 77, 79, 80, 81, 102, 159]) {
        for (final replacement in [
          _item(index, author: 'other'),
          _item(index, call: true),
          _item(index, forwarded: true),
          _item(index, date: '2024-01-03T11:04:00Z'),
          _item(index, date: 'invalid'),
          _item(index + 1000),
        ]) {
          final next = [...initial]..[index] = replacement;
          rows.update(next);
          // A replaced pivot advances to its surviving successor by contract.
          _compare(rows, next, index == 80 && replacement.id != '80' ? 81 : 80);
          if (index == 80 && replacement.id != '80') {
            rows.update(const []);
            rows.update(initial.sublist(80));
          }
          rows.update(initial);
          _compare(rows, initial, 80);
        }
      }
    },
  );

  test('random content replacement preserves every message and chronological anchor', () {
    final random = Random(324);
    for (final pivot in [0, 1, 29, 68, 109, 127]) {
      var items = List.generate(
        128,
        (i) => _item(i, forwarded: i % 13 == 2, call: i % 31 == 1),
      );
      final rows = _fromSnapshot(items, pivot);
      for (var run = 0; run < 16; run++) {
        final next = [...items];
        for (var k = 0; k < 18; k++) {
          final index = random.nextInt(next.length);
          final old = next[index];
          next[index] = old.withAction(
            MessageActionState(
              version: run + 1,
              forwarded: old.action.forwarded,
              unavailable: k.isOdd,
            ),
          );
        }
        rows.update(next);
        _compare(rows, next, pivot);
        items = next;
      }
    }
  });
}
