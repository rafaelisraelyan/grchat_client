import 'dart:async';

/// Window-local activity only. No account data, paths, names or snippets
/// are published. Secure operations only contribute to the busy check.
enum FileDirection { upload, download, privateTransfer }

typedef FileActivityState = ({
  int pending,
  int visible,
  FileDirection? direction,
  int? percent,
});

/// Updates are coalesced by whole percent and delivered outside the operation
/// callback. The installer reads [busy] synchronously before it exits.
class FileActivity {
  final _changes = StreamController<FileActivityState>.broadcast();
  final _operations = <Object, ({FileDirection direction, int? percent})>{};
  bool _queued = false;

  bool get busy => _operations.isNotEmpty;

  int _previews = 0;
  bool get previewing => _previews != 0;

  /// A still image owns its temporary file even after download has finished.
  /// Only the viewer releases it, once, including asynchronous deletion.
  Future<void> Function() retainPreview(Future<void> Function() remove) {
    final closed = Completer<void>();
    _previews++;
    final cleanup = privateTransfer(() async {
      try {
        await closed.future;
        await remove();
      } finally {
        _previews--;
      }
    });
    return () {
      if (!closed.isCompleted) closed.complete();
      return cleanup;
    };
  }

  FileActivityState get current {
    final visible = _operations.values.where(
      (e) => e.direction != FileDirection.privateTransfer,
    );
    final count = visible.length;
    final only = count == 1 ? visible.first : null;
    return (
      pending: _operations.length,
      visible: count,
      direction: only?.direction,
      percent: only?.percent,
    );
  }

  Stream<FileActivityState> get changes => _changes.stream;

  void _notify() {
    if (_queued) return;
    _queued = true;
    scheduleMicrotask(() {
      _queued = false;
      if (!_changes.isClosed) _changes.add(current);
    });
  }

  Future<T> track<T>(
    FileDirection direction,
    Future<T> Function(void Function(double) progress) operation, {
    void Function(double)? onProgress,
  }) async {
    final id = Object();
    _operations[id] = (direction: direction, percent: null);
    _notify();
    try {
      return await operation((value) {
        final active = _operations[id];
        if (active == null) return;
        if (direction != FileDirection.privateTransfer && value.isFinite) {
          final percent = (100 * value.clamp(0, 1)).floor();
          if (active.percent != percent) {
            _operations[id] = (direction: direction, percent: percent);
            _notify();
          }
        }
        onProgress?.call(value);
      });
    } finally {
      _operations.remove(id);
      _notify();
    }
  }

  Future<T> privateTransfer<T>(Future<T> Function() operation) =>
      track(FileDirection.privateTransfer, (_) => operation());

  Future<void> dispose() => _changes.close();
}

/// Shared across all sessions in this Dart isolate. Changing accounts must
/// not let a restart interrupt cleanup that still owns a temporary file.
final windowFiles = FileActivity();
