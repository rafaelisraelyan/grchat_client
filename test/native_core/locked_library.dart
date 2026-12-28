import 'dart:ffi' as ffi;
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:grchat_client/src/native_core/windows_library.dart';
import 'package:path/path.dart' as p;

typedef _Handle = ffi.Pointer<ffi.Void>;
typedef _Path = ffi.Pointer<Utf16>;
typedef _Dword = ffi.Uint32;
final _kernel = ffi.DynamicLibrary.open('kernel32.dll');
final _open = _kernel
    .lookupFunction<
      _Handle Function(_Path, _Dword, _Dword, _Handle, _Dword, _Dword, _Handle),
      _Handle Function(_Path, int, int, _Handle, int, int, _Handle)
    >('CreateFileW');
final _close = _kernel
    .lookupFunction<ffi.Int32 Function(_Handle), int Function(_Handle)>(
      'CloseHandle',
    );

/// Lock a private copy so the test cannot interfere with other processes.
Future<void> checkLockedLibraries() async {
  final temporary = await Directory.systemTemp.createTemp('grchat-dll-');
  addTearDown(() => temporary.delete(recursive: true));
  final research = await WindowsLibrary.research.testAssetPath(
    Platform.environment['UNIT_TEST_ASSETS']!,
  );
  const bridge = String.fromEnvironment('GRCHAT_NATIVE_TEST_DLL');
  for (final (module, source) in [
    (WindowsLibrary.core, bridge),
    (WindowsLibrary.research, research),
  ]) {
    final file = await File(source)
        .copy(p.join(temporary.path, module.fileName));
    final name = file.path.toNativeUtf16();
    // GENERIC_READ, share mode 0, OPEN_EXISTING.
    final handle = _open(name, 0x80000000, 0, ffi.nullptr, 3, 0, ffi.nullptr);
    calloc.free(name);
    expect(handle.address, isNot(-1), reason: 'exclusive read handle');
    var calls = 0;
    Future<void> load(String path) async {
      expect(path, file.path);
      calls++;
    }

    try {
      await expectLater(
        module.initializeTestFile(file.path, load),
        throwsStateError,
      );
      expect(calls, 0);
    } finally {
      expect(_close(handle), isNot(0));
    }
    await module.initializeTestFile(file.path, load);
    expect(calls, 1);
  }
}
