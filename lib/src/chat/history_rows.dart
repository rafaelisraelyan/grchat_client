import 'models.dart';

/// The two halves grow away from the first page. Loading older pages cannot
/// move every existing child to a new sliver index or invalidate its height.
class HistoryRows {
  final older = HistorySide._(reverse: true);
  final current = HistorySide._(reverse: false);
  List<Message> _previous = const [];
  int _split = 0;

  void update(List<Message> messages) {
    if (identical(_previous, messages)) return;
    final growth = messages.length - _previous.length;
    if (growth == 0 && _refreshContent(messages)) {
      _previous = messages;
      return;
    }
    if (_previous.isNotEmpty && growth > 0 && _matches(messages, growth)) {
      older._extend(messages.sublist(0, growth).reversed);
      _split += growth;
    } else if (_previous.isNotEmpty && growth > 0 && _matches(messages, 0)) {
      current._extend(messages.skip(_previous.length));
    } else {
      // Edits, deletions and snapshot replacement can change grouping across
      // an arbitrary boundary. Keep the pivot by id, but never reuse stale rows.
      _split = _findSplit(messages);
      older._clear();
      current._clear();
      if (_split > 0) older._extend(messages.sublist(0, _split).reversed);
      current._extend(messages.skip(_split));
    }
    _previous = messages;
  }

  // An edit, a reaction or the removal of a quote can leave all grouping
  // inputs unchanged. Check every position before reusing a single row.
  // Never reuse an old message object in place of updated permissions.
  bool _refreshContent(List<Message> next) {
    var first = next.length;
    var last = -1;
    for (var i = 0; i < next.length; i++) {
      final old = _previous[i];
      final item = next[i];
      if (identical(old, item)) continue;
      if (old.id != item.id ||
          old.channelId != item.channelId ||
          old.dmId != item.dmId ||
          old.authorId != item.authorId ||
          old.createdAt != item.createdAt ||
          old.isCall != item.isCall ||
          old.action.forwarded != item.action.forwarded) {
        return false;
      }
      if (first == next.length) first = i;
      last = i;
    }
    if (last == -1) return true;
    if (first < _split) older._replace(next, _split, first, last);
    if (last >= _split) current._replace(next, _split, first, last);
    return true;
  }

  int _findSplit(List<Message> messages) {
    if (_previous.isEmpty || messages.isEmpty) return 0;
    if (_split < _previous.length) {
      final pivot = _previous[_split].id;
      final index = messages.indexWhere((m) => m.id == pivot);
      if (index >= 0) return index;
    }
    // A deletion at the pivot must not move all negative-offset rows to
    // positive coordinates. Prefer the next surviving row on the same side.
    final positions = {
      for (var i = 0; i < messages.length; i++) messages[i].id: i,
    };
    for (var i = _split; i < _previous.length; i++) {
      final index = positions[_previous[i].id];
      if (index != null) return index;
    }
    for (var i = _split - 1; i >= 0; i--) {
      final index = positions[_previous[i].id];
      if (index != null) return index + 1;
    }
    return 0;
  }

  bool _matches(List<Message> next, int offset) {
    // Identity of the endpoints alone misses edits or deletions in the middle.
    for (var i = 0; i < _previous.length; i++) {
      if (!identical(next[i + offset], _previous[i])) return false;
    }
    return true;
  }

  bool startsDay(HistorySide side, int index) {
    final day = side[index].day;
    if (day == null) return false;
    final preceding = side.reverse
        ? older._rows.elementAtOrNull(index + 1)
        : index == 0
        ? older._rows.firstOrNull
        : current[index - 1];
    return preceding?.day != day;
  }
}

class HistoryRow {
  HistoryRow._(this.messages, this.day, this.anchorId);
  final List<Message> messages;
  final DateTime? day;
  final String anchorId;
}

class HistorySide {
  HistorySide._({required this.reverse});
  final bool reverse;
  final _rows = <HistoryRow>[];
  final _index = <String, int>{};
  int get length => _rows.length;
  HistoryRow operator [](int index) => _rows[index];
  int? indexOf(String id) => _index[id];

  void _clear() {
    _rows.clear();
    _index.clear();
  }

  // Both sides store each group's messages in chronological order. Only
  // the traversal of the groups themselves is reversed on the older side.
  void _replace(List<Message> source, int split, int first, int last) {
    var offset = split;
    for (var i = 0; i < _rows.length; i++) {
      final row = _rows[i];
      final count = row.messages.length;
      final start = reverse ? offset - count : offset;
      final end = start + count;
      offset = reverse ? start : end;
      if (reverse ? end <= first : start > last) break;
      if (end <= first || start > last) continue;
      for (var k = start; k < end; k++) {
        if (identical(source[k], row.messages[k - start])) continue;
        _rows[i] = HistoryRow._(
          source.sublist(start, end),
          row.day,
          row.anchorId,
        );
        break;
      }
    }
  }

  // A forward has its own attribution. Do not let a sender's comment,
  // adjacent forward or older page inherit that header in the same bubble.
  static bool _standalone(Message m) => m.isCall || m.action.forwarded;

  void _extend(Iterable<Message> page) {
    // Revisit at most one incomplete group, never parse dates for the entire
    // loaded history on an unrelated rebuild. The key stays at the inner edge.
    var pending = page;
    if (_rows.isNotEmpty &&
        _rows.last.messages.length < 12 &&
        !_standalone(_rows.last.messages.first)) {
      final edge = _rows.removeLast();
      _index.remove(edge.anchorId);
      final previous = reverse ? edge.messages.reversed : edge.messages;
      pending = previous.followedBy(page);
    }
    DateTime? previousTime;
    DateTime? day;
    DateTime? boundary;
    var group = <Message>[];
    void finish() {
      if (group.isEmpty) return;
      final key = group.first.id;
      _index[key] = _rows.length;
      _rows.add(
        HistoryRow._(reverse ? group.reversed.toList() : group, day, key),
      );
      group = [];
    }

    for (final message in pending) {
      final time = DateTime.tryParse(message.createdAt);
      if (time != null &&
          (day == null ||
              boundary == null ||
              time.isBefore(day) ||
              !time.isBefore(boundary))) {
        final local = time.toLocal();
        if (day == null ||
            local.year != day.year ||
            local.month != day.month ||
            local.day != day.day) {
          finish();
          day = DateTime(local.year, local.month, local.day);
          boundary = _ordinaryDayEnd(day);
        }
      }
      if (_standalone(message) ||
          group.length == 12 ||
          (group.isNotEmpty &&
              (group.last.authorId != message.authorId ||
                  (time != null &&
                      previousTime != null &&
                      time.difference(previousTime).abs().inMinutes > 5)))) {
        finish();
      }
      group.add(message);
      if (_standalone(message)) finish();
      previousTime = time;
    }
    finish();
  }

  // Only reuse a local calendar interval for an ordinary 24-hour day.
  // Transition days and the end of the representable range use the original
  // per-message conversion. Never derive tomorrow from a fixed duration.
  static DateTime? _ordinaryDayEnd(DateTime day) {
    if (day.year >= 275760 || day.hour != 0 || day.minute != 0) return null;
    final next = DateTime(day.year, day.month, day.day + 1);
    if (next.hour != 0 ||
        next.minute != 0 ||
        next.difference(day) != const Duration(days: 1)) {
      return null;
    }
    return next;
  }
}
