import 'dart:ffi' as ffi;

import 'package:ffi/ffi.dart';

// GetProcessTimes sums all threads (including worker isolates and Tokio).
// FILETIME on Windows x64 is a little-endian 64-bit count of 100 ns units.
typedef _Time = ffi.Pointer<ffi.Uint64>;
typedef _Handle = ffi.Pointer<ffi.Void>;
final _system = ffi.DynamicLibrary.open('kernel32.dll');
final _process = _system.lookupFunction<_Handle Function(), _Handle Function()>(
  'GetCurrentProcess',
);
final _times = _system
    .lookupFunction<
      ffi.Int32 Function(_Handle, _Time, _Time, _Time, _Time),
      int Function(_Handle, _Time, _Time, _Time, _Time)
    >('GetProcessTimes');
final _handleCount = _system
    .lookupFunction<
      ffi.Int32 Function(_Handle, ffi.Pointer<ffi.Uint32>),
      int Function(_Handle, ffi.Pointer<ffi.Uint32>)
    >('GetProcessHandleCount');

int processHandles() {
  final value = calloc<ffi.Uint32>();
  try {
    if (_handleCount(_process(), value) == 0) {
      throw StateError('GetProcessHandleCount failed');
    }
    return value.value;
  } finally {
    calloc.free(value);
  }
}

int processCpuUs() {
  final values = calloc<ffi.Uint64>(4);
  try {
    if (_times(_process(), values, values + 1, values + 2, values + 3) == 0) {
      throw StateError('GetProcessTimes failed');
    }
    return (values[2] + values[3]) ~/ 10;
  } finally {
    calloc.free(values);
  }
}

Map<String, int> distribution(Iterable<int> source, {int unitsPerUs = 1}) {
  final samples = source.toList()..sort();
  int p(double q) => samples[(q * samples.length).ceil() - 1];
  return {
    'n': samples.length,
    'p50': p(.50),
    'p95': p(.95),
    'p99': p(.99),
    'max': samples.last,
    'over_16_67_ms': samples.where((v) => v > 16667 * unitsPerUs).length,
  };
}
