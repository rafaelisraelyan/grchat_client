import 'package:flutter_test/flutter_test.dart';
import 'package:grchat_client/src/chat/history_rows.dart';
import 'package:grchat_client/src/chat/models.dart';

Message _timestamp(int i, String value) => Message(
  id: '$i',
  channelId: 'room',
  authorId: 'author',
  authorNick: 'author',
  text: 'synthetic',
  createdAt: value,
);

/// Independent reference for the original per-message local day conversion.
/// Keep invalid dates in the previous group, including on the reversed side.
List<(List<String>, DateTime?)> _reference(
  Iterable<Message> items,
  bool older,
) {
  final groups = <(List<String>, DateTime?)>[];
  DateTime? day;
  DateTime? previous;
  var current = <String>[];
  void finish() {
    if (current.isEmpty) return;
    groups.add((older ? current.reversed.toList() : current, day));
    current = [];
  }

  for (final m in items) {
    final parsed = DateTime.tryParse(m.createdAt)?.toLocal();
    final local = parsed == null
        ? day
        : DateTime(parsed.year, parsed.month, parsed.day);
    if (day != local ||
        current.length == 12 ||
        parsed != null &&
            previous != null &&
            parsed.difference(previous).abs().inMinutes > 5) {
      finish();
    }
    day = local;
    previous = parsed;
    current.add(m.id);
  }
  finish();
  return groups;
}

void _verify(List<String> labels, int pivot) {
  final items = List.generate(labels.length, (i) => _timestamp(i, labels[i]));
  final rows = HistoryRows()
    ..update(items.sublist(pivot))
    ..update(items);
  for (final side in [rows.current, rows.older]) {
    final expected = _reference(
      side.reverse ? items.sublist(0, pivot).reversed : items.skip(pivot),
      side.reverse,
    );
    expect(side.length, expected.length);
    for (var i = 0; i < side.length; i++) {
      final row = side[i];
      expect(row.messages.map((m) => m.id), expected[i].$1);
      expect(row.day, expected[i].$2);
      expect(side.indexOf(row.anchorId), i);
    }
  }
}

void main() {
  test(
    'local midnight with explicit offsets, invalid dates and unsorted input',
    () {
      final midnight = DateTime(2026, 1, 1);
      final labels = <String>[
        'not a date',
        midnight
            .subtract(const Duration(microseconds: 1))
            .toUtc()
            .toIso8601String(),
        midnight.toIso8601String(),
        midnight.toUtc().toIso8601String(),
        midnight.subtract(const Duration(seconds: 1)).toIso8601String(),
        '2026-01-01T04:30:01.000+04:30',
        '2025-12-31T16:30:02.000-07:30',
        '2025-12-31T23:59:59.999Z',
        '',
        '2026-02-31T04:50:01.000Z',
        '2026-12-31T23:59:59.999-09:00',
        '2027-01-01T00:00:00.001+05:00',
        '+275760-09-11T00:00:00Z',
        '+275760-09-12T00:00:00Z',
      ];
      for (var pivot = 0; pivot < labels.length; pivot++) {
        _verify(labels, pivot);
      }
    },
  );

  test(
    'dense pages crossing calendar and seasonal boundaries in either direction',
    () {
      for (final anchor in [
        DateTime(1999, 12, 31),
        DateTime(2000, 2, 29),
        DateTime(2011, 3, 27),
        DateTime(2014, 10, 26),
        DateTime(2024, 3, 10),
        DateTime(2024, 3, 31),
        DateTime(2024, 10, 27),
        DateTime(2024, 11, 3),
      ]) {
        final start = anchor.toUtc().subtract(const Duration(hours: 12));
        final labels = [
          for (var i = 0; i < 720; i++)
            start.add(Duration(minutes: i * 4)).toIso8601String(),
        ];
        for (final pivot in [0, 180, 359, 493, 719]) {
          _verify(labels, pivot);
        }
      }
    },
  );
}
