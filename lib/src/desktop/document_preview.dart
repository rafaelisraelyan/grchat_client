import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:flutter/foundation.dart';

const _documentFormats = {
  'csv',
  'doc',
  'docx',
  'odt',
  'pdf',
  'ppt',
  'pptx',
  'rtf',
  'txt',
  'xls',
  'xlsx',
};

bool canOpenDocumentPreview(String? path, String extension) =>
    !kIsWeb &&
    Platform.isWindows &&
    path != null &&
    _documentFormats.contains(extension) &&
    path.toLowerCase().endsWith('.$extension');

/// Opens a user-selected document in its Windows file association.
Future<bool> openDocumentPreview(String path, String extension) async {
  if (!canOpenDocumentPreview(path, extension)) return false;
  final file = File(path).absolute;
  try {
    final actualPath = await file.resolveSymbolicLinks();
    if (!canOpenDocumentPreview(actualPath, extension) ||
        await FileSystemEntity.type(actualPath) != FileSystemEntityType.file) {
      return false;
    }
    final execute = DynamicLibrary.open(
      'shell32.dll',
    ).lookupFunction<_ShellExecuteNative, _ShellExecuteDart>('ShellExecuteW');
    return using<bool>((arena) {
      final result = execute(
        nullptr,
        'open'.toNativeUtf16(allocator: arena),
        actualPath.toNativeUtf16(allocator: arena),
        nullptr,
        nullptr,
        1, // SW_SHOWNORMAL
      );
      return result > 32;
    });
  } on FileSystemException {
    return false;
  } on ArgumentError {
    return false;
  }
}

typedef _ShellExecuteNative = IntPtr Function(
  Pointer<Void>,
  Pointer<Utf16>,
  Pointer<Utf16>,
  Pointer<Utf16>,
  Pointer<Utf16>,
  Int32,
);
typedef _ShellExecuteDart = int Function(
  Pointer<Void>,
  Pointer<Utf16>,
  Pointer<Utf16>,
  Pointer<Utf16>,
  Pointer<Utf16>,
  int,
);
