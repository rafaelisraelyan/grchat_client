import 'dart:math' as math;

/// Peak levels derived from dBFS samples. Older bins are merged pairwise
/// as the take grows, so memory is bounded even during a long recording.
class CaptureWaveform {
  static const maxPeaks = 96;

  final List<int> _bins = [];
  int _samplesPerBin = 1;
  int _pendingPeak = 0;
  int _pendingCount = 0;

  static int peakFromDbfs(double dbfs) => dbfs.isFinite
      ? (math.pow(10, math.min(0.0, dbfs) / 20) * 255).round()
      : 0;

  void addDbfs(double dbfs) {
    final peak = peakFromDbfs(dbfs);
    _pendingPeak = math.max(_pendingPeak, peak);
    _pendingCount++;
    if (_pendingCount < _samplesPerBin) return;

    _bins.add(_pendingPeak);
    _pendingPeak = 0;
    _pendingCount = 0;
    if (_bins.length < maxPeaks) return;

    for (var index = 0; index < maxPeaks ~/ 2; index++) {
      _bins[index] = math.max(_bins[2 * index], _bins[2 * index + 1]);
    }
    _bins.length = maxPeaks ~/ 2;
    _samplesPerBin *= 2;
  }

  List<int> snapshot() =>
      List.unmodifiable([..._bins, if (_pendingCount > 0) _pendingPeak]);
}
