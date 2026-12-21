/// Bounded, per-selection correlation of a live insert and the receipt for a
/// send from this client. No message content, request keys or durable state.
class MessageArrivals {
  final _inserted = <String>{};
  final _sent = <String>{};
  final _seen = <String>{};
  // Removals come only from the committed message_deleted push. A page
  // replacement, permissions change or trimmed history isn't a deletion.
  final _removed = <String>{};
  void removed(String id) {
    _inserted.remove(id);
    _sent.remove(id);
    _removed.add(id);
    if (_removed.length > 32) _removed.remove(_removed.first);
  }

  Set<String> takeRemoved() {
    if (_removed.isEmpty) return const {};
    final result = Set.of(_removed);
    _removed.clear();
    return result;
  }

  int _revision = 0;
  int get revision => _revision;

  void reset() {
    _revision++;
    _removed.clear();
    _inserted.clear();
    _seen.clear();
    _sent.clear();
  }

  void inserted(String id) {
    if (id.isEmpty || !_seen.add(id)) return;
    if (_seen.length > 128) _seen.remove(_seen.first);
    _inserted.add(id);
    if (_inserted.length > 4) _inserted.remove(_inserted.first);
  }

  void confirmed(int revision, Object? id) {
    if (revision != _revision || id is! String || id.isEmpty) return;
    _sent.add(id);
    if (_sent.length > 8) _sent.remove(_sent.first);
  }

  /// A signed push can reach the renderer while the local operation journal
  /// is still committing the receipt. Only the currently entering row may
  /// consume that receipt, and at most once.
  bool takeReceipt(int revision, String id) =>
      revision == _revision && _seen.contains(id) && _sent.remove(id);

  /// Drain at most once in the current selection. A confirmation alone
  /// cannot trigger a send effect (for example after an uncertain retry).
  Map<String, MessageArrival> take({required bool visible}) {
    if (_inserted.isEmpty) return const {};
    final result = <String, MessageArrival>{};
    final last = _inserted.where(_sent.contains).lastOrNull;
    for (final id in _inserted) {
      final local = _sent.remove(id);
      if (visible) {
        result[id] = (index: result.length, local: local, last: id == last);
      }
    }
    _inserted.clear();
    return result;
  }
}

typedef MessageArrival = ({int index, bool local, bool last});
