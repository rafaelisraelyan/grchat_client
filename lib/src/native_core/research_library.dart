import 'package:openmls/openmls.dart';

import 'native_connection.dart' show ensureCoreLibrary, nativeCoreEnabled;
import 'windows_library.dart';

Future<void>? _research;

/// Shared by the two existing Windows vault entry points. Ordinary chat
/// and offline access to a local archive never initialize OpenMLS here.
Future<void> ensureResearchLibrary() => _research ??= _initializeResearch();

Future<void> _initializeResearch() async {
  // FRB 2.13.0 installs one shutdown watcher per isolate, shared by all
  // libraries. OpenMLS 4.1.0 also accounts for its own DLL. Let Core own
  // the first watcher when both are enabled, so a worker exiting cannot
  // disable the main isolate's asynchronous Core replies.
  if (nativeCoreEnabled) await ensureCoreLibrary();
  await WindowsLibrary.research.initialize(
    (path) => Openmls.init(libraryPath: path),
  );
}
