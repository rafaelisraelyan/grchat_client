import 'dart:convert';
import 'dart:ffi' as ffi;
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

typedef _Handle = ffi.Pointer<ffi.Void>;
typedef _Path = ffi.Pointer<Utf16>;
typedef WindowsLibraryInitializer = Future<void> Function(String);

final _kernel = ffi.DynamicLibrary.open('kernel32.dll');
final _load = _kernel
    .lookupFunction<
      _Handle Function(_Path, _Handle, ffi.Uint32),
      _Handle Function(_Path, _Handle, int)
    >('LoadLibraryExW');
final _free = _kernel
    .lookupFunction<ffi.Int32 Function(_Handle), int Function(_Handle)>(
      'FreeLibrary',
    );

const _dllLoadDir = 0x100;
const _system32 = 0x800;

bool get _flutterTest =>
    kDebugMode &&
    Platform.environment.containsKey('FLUTTER_TEST') &&
    p.basename(Platform.resolvedExecutable).toLowerCase() ==
        'flutter_tester.exe';

Never _unavailable() =>
    throw StateError('Required Windows library unavailable');

/// The application trusts its installation directory. The test runner uses
/// its own build artifacts and never resolves a DLL against Directory.current.
enum WindowsLibrary {
  core('grchat_bridge.dll'),
  research('openmls_frb.dll');

  const WindowsLibrary(this.fileName);
  final String fileName;

  Future<void> initialize(WindowsLibraryInitializer initialize) async {
    if (!Platform.isWindows) throw UnsupportedError('Windows DLL required');
    final path = !_flutterTest
        ? p.join(p.dirname(Platform.resolvedExecutable), fileName)
        : switch (this) {
            core => const String.fromEnvironment('GRCHAT_NATIVE_TEST_DLL'),
            research => await _testAsset(
              Platform.environment['UNIT_TEST_ASSETS'] ?? '',
            ),
          };
    await _initializeAt(path, initialize);
  }

  Future<String> _testAsset(String assets) async {
    if (!p.isAbsolute(assets) || p.basename(assets) != 'unit_test_assets') {
      _unavailable();
    }
    final manifest = File(p.join(assets, 'NativeAssetsManifest.json'));
    if (!await manifest.exists() || await manifest.length() > 1024 * 1024) {
      _unavailable();
    }
    final expected = p.join(
      p.dirname(assets),
      'native_assets',
      'windows',
      fileName,
    );
    final data = jsonDecode(await manifest.readAsString());
    if (data
        case {
          'native-assets': {
            'windows_x64': {
              'package:openmls/openmls': ['absolute', String path],
            },
          },
        }
        when p.isAbsolute(path) && p.equals(path, expected)) {
      return expected;
    }
    _unavailable();
  }

  Future<void> _initializeAt(
    String path,
    WindowsLibraryInitializer initialize,
  ) async {
    if (!p.isAbsolute(path) ||
        p.basename(path) != fileName ||
        path.contains('\x00') ||
        p.split(path).any((part) => part == '..' || part == '.') ||
        await FileSystemEntity.type(path, followLinks: false) !=
            FileSystemEntityType.file ||
        !p.equals(await File(path).resolveSymbolicLinks(), path)) {
      _unavailable();
    }

    // Load dependencies only from the same directory and System32. Hold one
    // temporary OS reference while FRB acquires its own by the same full path.
    // Do not change process-wide search settings or close FRB's reference.
    final name = path.toNativeUtf16();
    try {
      final module = _load(name, ffi.nullptr, _dllLoadDir | _system32);
      if (module == ffi.nullptr) _unavailable();
      try {
        await initialize(path);
      } finally {
        _free(module);
      }
    } finally {
      calloc.free(name);
    }
  }

  @visibleForTesting
  Future<void> initializeTestFile(
    String path,
    WindowsLibraryInitializer initialize,
  ) async {
    if (!_flutterTest) _unavailable();
    await _initializeAt(path, initialize);
  }

  @visibleForTesting
  Future<String> testAssetPath(String assets) async {
    if (!_flutterTest || this != research) _unavailable();
    return _testAsset(assets);
  }
}
