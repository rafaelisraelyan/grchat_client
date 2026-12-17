import 'dart:io';

/// Cross-process camera ownership. Windows capture devices serve exactly
/// one grabber; two grchat instances racing getUserMedia both "open" the
/// device but receive no frames. A temp-file exclusive lock arbitrates:
/// the first instance that reaches a video call keeps the camera, the
/// other one opens audio/video-if-free and stays a receiver.
///
/// The lock is advisory between grchat instances only (other apps that do
/// not know about the file can still race Windows itself, exactly as
/// before); it exists to stop our own instances from stealing frames from
/// each other.
abstract final class CameraLock {
  static final _lock = CameraReservation(
    File(
      '${Directory.systemTemp.path}${Platform.pathSeparator}'
      'grchat_camera.lock',
    ),
  );

  static CameraReservation get shared => _lock;

  static bool acquire({Object? owner}) => _lock.acquire(owner: owner);
  static Future<bool> acquireForNote(Object owner, bool Function() cancelled) =>
      _lock.acquireForNote(owner, cancelled);
  static void release({Object? owner}) => _lock.release(owner: owner);
}

/// A call can reacquire its own lock across switch-off and switch-on.
/// A video note has a unique token. Late cleanup in either path must not
/// free the other path's lock, even though they share a process and file.
final class CameraReservation {
  CameraReservation(this._file);

  final File _file;
  RandomAccessFile? _raf;
  Object? _owner;

  // On Windows a terminated process can signal exit before the OS releases
  // its file locks. Give cleanup one bounded turn without touching hardware.
  Future<bool> acquireForNote(Object owner, bool Function() cancelled) async {
    if (cancelled()) return false;
    if (acquire(owner: owner)) return true;
    if (_raf != null) return false;
    await Future<void>.delayed(const Duration(milliseconds: 40));
    return !cancelled() && acquire(owner: owner);
  }

  /// Tries to take exclusive ownership. A conflict leaves the file alone.
  /// The calling workflow decides how to present an unavailable camera.
  bool acquire({Object? owner}) {
    if (_raf != null) return identical(_owner, owner);
    RandomAccessFile? opened;
    try {
      opened = _file.openSync(mode: FileMode.append);
      opened.lockSync(FileLock.exclusive);
      _raf = opened;
      _owner = owner;
      return true;
    } catch (_) {
      try {
        opened?.closeSync();
      } catch (_) {}
      return false;
    }
  }

  void release({Object? owner}) {
    if (!identical(_owner, owner)) return;
    _owner = null;
    final raf = _raf;
    _raf = null;
    if (raf == null) return;
    try {
      raf.unlockSync();
    } catch (_) {}
    try {
      raf.closeSync();
    } catch (_) {}
    // Keep the lock path stable while another process may be opening it.
  }
}
