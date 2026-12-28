// Separate Windows diagnostic, ordinary synthetic chat only. No account,
// archive, key material, endpoints or network traffic.
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:grchat_client/src/chat/history_rows.dart';
import 'package:grchat_client/src/chat/models.dart';

import 'windows_metrics.dart';

const _warm = 4;
const _measure = 40;

class _Cases {
  final latency = <String, List<int>>{};
  final cpuUs = <String, int>{};
  var sampledPeak = 0;

  void record(String name, int us, int cpu) {
    (latency[name] ??= []).add(us);
    cpuUs[name] = (cpuUs[name] ?? 0) + cpu;
    sampledPeak = max(sampledPeak, ProcessInfo.currentRss);
  }

  T run<T>(String name, T Function() operation) {
    final cpu = processCpuUs();
    final started = Stopwatch()..start();
    final result = operation();
    record(name, started.elapsedMicroseconds, processCpuUs() - cpu);
    return result;
  }

  Map<String, Object> summary() => {
    'latency_us': latency.map(
      (name, values) => MapEntry(name, distribution(values)),
    ),
    'process_cpu_us': cpuUs,
    'peak_sampled_rss_bytes': sampledPeak,
  };
}

Map<String, dynamic> _row(int i, int payload) => {
  'message_id': 'synthetic-$i',
  'dm_id': 'fixture',
  'author_id': ((i ~/ 4) % 3).toString(),
  'author_nick': 'author',
  'created_at': DateTime.utc(2026, 12, 1, 0, i).toIso8601String(),
  'text': (i % 41 == 0 ? 'Проверка ' : 'строка ') + 'x' * payload,
  if (i % 83 == 0) 'forwarded': true,
};

Map<String, dynamic> _decode(String line) =>
    jsonDecode(line) as Map<String, dynamic>;

Future<Map<String, Object>> _page() async {
  final packet = jsonEncode({
    'type': 'history',
    'messages': [for (var i = 0; i < 100; i++) _row(i, 1024)],
  });
  final stats = _Cases();
  for (var i = -_warm; i < _measure; i++) {
    final selected = i < 0 ? _Cases() : stats;
    final cpu = processCpuUs();
    final elapsed = Stopwatch()..start();
    final page = packet.length > 65536
        ? await compute(_decode, packet)
        : _decode(packet);
    final decoded = elapsed.elapsedMicroseconds;
    final messages = (page['messages'] as List)
        .cast<Map<String, dynamic>>()
        .map(Message.fromJson)
        .toList();
    final rows = HistoryRows()..update(messages);
    final total = elapsed.elapsedMicroseconds;
    selected.record('decode_and_project', total, processCpuUs() - cpu);
    (selected.latency['decode'] ??= []).add(decoded);
    (selected.latency['map_and_project'] ??= []).add(total - decoded);
    _equal(rows.current[0].messages.first.id, 'synthetic-0');
    _equal(
      rows.current[rows.current.length - 1].messages.last.id,
      'synthetic-99',
    );
  }
  return {
    'case': 'synthetic-page',
    'rows': 100,
    'utf8_bytes': utf8.encode(packet).length,
    ...stats.summary(),
  };
}

Map<String, Object> _projection(int count) {
  final messages = List.generate(count, (i) => Message.fromJson(_row(i, 96)));
  final stats = _Cases();
  final split = count - 100;
  final rows = HistoryRows()..update(messages.sublist(split));
  rows.update(messages);
  var active = messages;
  final start = ProcessInfo.currentRss;
  for (var i = -_warm; i < _measure; i++) {
    final selected = i < 0 ? _Cases() : stats;
    final index = i.isEven ? count ~/ 2 : count - 9;
    final changed = selected.run('one_reaction', () {
      final next = List<Message>.of(active);
      next[index] = active[index].withAction(
        MessageActionState(
          version: i + _warm + 1,
          forwarded: active[index].action.forwarded,
        ),
      );
      rows.update(next);
      return next;
    });
    active = changed;
    final snapshot = selected.run(
      'fresh_projection',
      () => HistoryRows()..update(active),
    );
    _equal(snapshot.current[0].messages.first.id, active.first.id);
    // Look up existing anchors in memory. This does not search the vault.
    final checksum = selected.run('anchor_512', () {
      var result = 0;
      for (var j = 0; j < 512; j++) {
        final k = (j * 17) % rows.older.length;
        final anchor = rows.older[k].anchorId;
        result += (rows.older.indexOf(anchor)! - k).abs() * 513;
        if (rows.startsDay(rows.older, k)) result++;
      }
      return result;
    });
    _equal(checksum <= 512, true);
    final matches = selected.run('linear_scan', () {
      var result = 0;
      for (final m in active) {
        if (m.text.toLowerCase().contains('проверка')) result++;
      }
      return result;
    });
    _equal(matches, (count + 40) ~/ 41);
    final side = index < split ? rows.older : rows.current;
    _equal(_sideContains(side, active[index]), true);
    _equal(rows.current[0].messages.first.id, messages[split].id);
  }
  return {
    'case': 'synthetic-projection',
    'rows': count,
    'initial_rss_bytes': start,
    'final_rss_bytes': ProcessInfo.currentRss,
    ...stats.summary(),
  };
}

bool _sideContains(HistorySide side, Message expected) {
  for (var i = 0; i < side.length; i++) {
    if (side[i].messages.any((item) => identical(item, expected))) return true;
  }
  return false;
}

void _equal<T>(T actual, T expected) {
  if (actual != expected) throw StateError('Storage projection mismatch');
}

Future<List<Map<String, Object>>> sampleRows() async => [
  await _page(),
  for (final size in [1000, 5000, 10000]) _projection(size),
];

Future<void> main(List<String> args) async {
  if (!kProfileMode || !Platform.isWindows || args.length != 1) exit(64);
  final output = File(args.single);
  if (!output.isAbsolute || await output.exists()) exit(65);
  await output.create(exclusive: true);
  try {
    WidgetsFlutterBinding.ensureInitialized();
    final samples = await sampleRows();
    await output.writeAsString(jsonEncode(samples), flush: true);
  } catch (_) {
    exit(1);
  }
  exit(0);
}
