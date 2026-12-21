import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:package_info_plus/package_info_plus.dart';
import 'package:crypto/crypto.dart';
import 'package:cryptography/cryptography.dart' as cg;
import 'package:riverpod/riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../call/call_diagnostics.dart';
import '../media/media_playback.dart';
import 'release_version.dart';
import 'update_activity.dart';

/// Self-update from the public grchat-releases repo (anonymous GitHub API).
/// Stable channel tracks full releases, beta also takes prereleases.
enum UpdateChannel { release, beta }

class UpdateInfo {
  UpdateInfo({
    required this.version,
    required this.tag,
    required this.url,
    required this.sizeBytes,
    required this.prerelease,
    this.sha256Url,
    this.sigUrl,
    this.notes = '',
  });
  final String version;
  final String tag;
  final String url;
  final int sizeBytes;
  final bool prerelease;
  final String notes;

  /// URL of the `<asset>.sha256` sidecar, if the release published one.
  /// Integrity only (catches a corrupt download); it is NOT the trust gate,
  /// because it lives in the same release as the zip.
  final String? sha256Url;

  /// URL of the `<asset>.sig` Ed25519 signature (hex). The trust gate:
  /// no valid signature means no install.
  final String? sigUrl;
}

enum UpdateStatus {
  idle,
  checking,
  available,
  downloading,
  verifying,
  ready,
  installing,
  uptodate,
  error,
}

/// The only update artifact retained between the user's two explicit
/// actions is the private copy of the signed archive and its verified digest.
typedef _Prepared = ({File archive, String digest});

final class _BusyInstallation implements Exception {
  const _BusyInstallation(this.blocker);
  final RestartBlocker blocker;
}

/// One periodic job per desktop window. A background failure must not
/// erase a known release or replace a more important system status.
class UpdatePoller {
  UpdatePoller(this.check);
  final Future<void> Function() check;
  static const interval = Duration(minutes: 25);
  Timer? _timer;
  bool _running = false;

  void start() {
    if (_timer != null) return;
    _timer = Timer.periodic(interval, (_) => unawaited(_poll()));
    unawaited(_poll());
  }

  Future<void> _poll() async {
    if (_running || _timer == null) return;
    _running = true;
    try {
      await check();
    } catch (error) {
      // A periodic timer cannot expose an unhandled transport failure.
      dlog('background update check failed: ${error.runtimeType}');
    } finally {
      _running = false;
    }
  }

  void dispose() {
    _timer?.cancel();
    _timer = null;
  }
}

class UpdateUiState {
  const UpdateUiState({
    this.status = UpdateStatus.idle,
    this.info,
    this.progress,
    this.message,
  });
  final UpdateStatus status;
  final UpdateInfo? info;
  final double? progress;
  final String? message;
}

class UpdateCenter extends Notifier<UpdateUiState> {
  static const _releasesApi =
      'https://api.github.com/repos/rafaelisraelyan/grchat-releases/releases';
  static const _demo = bool.fromEnvironment('GRCHAT_ATLAS31_DEMO');
  static const _assetName = 'grchat_client-windows.zip';
  static const _channelKey = 'update_channel';
  static const _ioTimeout = Duration(seconds: 15);
  static const _maxArchiveBytes = 256 * 1024 * 1024;
  var _generation = 0;
  var _committing = false;
  bool _checking = false;
  bool _quitting = false;
  final _outstanding = <Future<void>>{};
  HttpClient? _activeDownload;
  _Prepared? _prepared;
  Timer? _expiry;
  static const _research = bool.fromEnvironment('GRCHAT_EXPERIMENTAL_MLS');

  /// Ed25519 public key (64 hex chars) that release zips must be signed
  /// with. Generate the pair with `dart run tool/sign_release.dart keygen`,
  /// paste the PUBLIC half here, keep the private half off GitHub.
  /// Empty = signing not configured yet: installs are refused (fail closed).
  static const updatePublicKeyHex =
      '73579ee6e06d793b066f6efed6ec87d15481b8d419dc0184a15b7b4ee4b1ad0c';

  /// In-place install only exists on Windows (PowerShell + framework ZIP support).
  /// Other platforms see the version notice and fetch the dmg by hand.
  static bool get supportsInstall => Platform.isWindows && !_demo && !_research;

  @override
  UpdateUiState build() {
    ref.onDispose(() => unawaited(shutdown()));
    return const UpdateUiState();
  }

  // An old cancelled download may be cleaning up while the next one starts.
  // Wait for this window's work only. Never enumerate other updater folders.
  Future<void> _own(Future<void> Function() work) async {
    final done = Completer<void>();
    _outstanding.add(done.future);
    try {
      await work();
    } finally {
      _outstanding.remove(done.future);
      done.complete();
    }
  }

  Future<void> shutdown() async {
    if (!_quitting) {
      _quitting = true;
      ++_generation;
      _activeDownload?.close(force: true);
      _activeDownload = null;
      _discard();
    }
    await Future.wait(_outstanding.toList());
  }

  void _discard() {
    _expiry?.cancel();
    _expiry = null;
    final prepared = _prepared;
    _prepared = null;
    if (prepared != null) unawaited(_own(() => _cleanup(prepared.archive)));
  }

  Future<void> _cleanup(File zip) async {
    try {
      if (await zip.exists()) await zip.delete();
      final directory = zip.parent;
      if (await directory.exists() && await directory.list().isEmpty) {
        await directory.delete();
      }
    } on FileSystemException catch (error) {
      dlog('update cleanup failed: ${error.runtimeType}');
    }
  }

  bool get _inProgress => switch (state.status) {
    UpdateStatus.downloading ||
    UpdateStatus.verifying ||
    UpdateStatus.installing => true,
    _ => false,
  };

  Future<UpdateChannel> channel() async {
    final prefs = await SharedPreferences.getInstance();
    return (prefs.getString(_channelKey) ?? 'release') == 'beta'
        ? UpdateChannel.beta
        : UpdateChannel.release;
  }

  Future<void> setChannel(UpdateChannel c) async {
    if (_quitting || _committing || _inProgress) return;
    final generation = ++_generation;
    _discard();
    state = const UpdateUiState();
    final prefs = await SharedPreferences.getInstance();
    if (generation != _generation) return;
    await prefs.setString(
      _channelKey,
      c == UpdateChannel.beta ? 'beta' : 'release',
    );
    if (!ref.mounted || generation != _generation) return;
    ref.invalidate(updateChannelProvider);
    if (!_committing) state = const UpdateUiState();
  }

  Future<String> currentVersion() async {
    final info = await PackageInfo.fromPlatform();
    if (!Platform.isWindows || info.buildNumber.isEmpty) return info.version;
    return '${info.version}+${info.buildNumber}';
  }

  Future<void> check() => _check(background: false);
  Future<void> checkInBackground() => _check(background: true);

  Future<void> _check({required bool background}) async {
    if (_quitting || (background && (!supportsInstall || _checking))) return;
    if (_demo || _research) {
      state = const UpdateUiState(
        status: UpdateStatus.error,
        message: _demo
            ? 'В демоверсии обновления отключены'
            : 'Для исследовательской сборки нужен отдельный пакет',
      );
      return;
    }
    if (_committing || _inProgress || _prepared != null || _checking) return;
    final generation = ++_generation;
    _checking = true;
    if (!background) state = const UpdateUiState(status: UpdateStatus.checking);
    try {
      final ch = await channel();
      final rel = await _latestInfo(ch);
      final current = ReleaseVersion.parse(await currentVersion());
      if (generation != _generation) return;
      if (current == null) {
        throw const FormatException('Unknown installed version');
      }
      if (rel == null) {
        if (background) return;
        state = const UpdateUiState(
          status: UpdateStatus.error,
          message: 'Релизов пока нет',
        );
        return;
      }
      if (ReleaseVersion.parse(rel.version)!.compareTo(current) > 0) {
        state = UpdateUiState(status: UpdateStatus.available, info: rel);
      } else {
        state = const UpdateUiState(status: UpdateStatus.uptodate);
      }
    } catch (e) {
      if (generation != _generation) return;
      // Raw exceptions never reach the UI; the detail goes to the log.
      dlog('update check failed: ${e.runtimeType}');
      if (background) return;
      state = const UpdateUiState(
        status: UpdateStatus.error,
        message: 'Не вышло проверить обновление',
      );
    } finally {
      _checking = false;
    }
  }

  void cancelDownload() {
    if (state.status != UpdateStatus.downloading) return;
    ++_generation;
    _activeDownload?.close(force: true);
    _activeDownload = null;
    state = UpdateUiState(status: UpdateStatus.available, info: state.info);
  }

  Future<void> download() => _own(_runDownload);

  Future<void> _runDownload() async {
    if (_quitting) return;
    final info = state.info;
    if (info == null ||
        !supportsInstall ||
        state.status != UpdateStatus.available) {
      return;
    }
    final generation = ++_generation;
    void requireCurrent() {
      if (generation != _generation) throw StateError('Update cancelled');
    }

    state = UpdateUiState(
      status: UpdateStatus.downloading,
      info: info,
      progress: 0,
    );
    File? archive;
    try {
      final temporary = await Directory.systemTemp.createTemp('grchat_upd');
      final zip = File.fromUri(temporary.uri.resolve('update.zip'));
      archive = zip;
      requireCurrent();
      var reported = 0;
      await _download(info.url, zip, info.sizeBytes, (p) {
        requireCurrent();
        final percent = (100 * p).floor();
        if (percent == reported) return;
        reported = percent;
        state = UpdateUiState(
          status: UpdateStatus.downloading,
          info: info,
          progress: p,
        );
      });
      requireCurrent();
      state = UpdateUiState(status: UpdateStatus.verifying, info: info);
      final digest = await _verify(zip, info);
      requireCurrent();
      if (digest == null) {
        state = UpdateUiState(
          status: UpdateStatus.error,
          info: info,
          message: 'Обновление не прошло проверку подписи',
        );
        return;
      }
      final ready = (archive: zip, digest: digest);
      _prepared = ready;
      archive = null;
      _expiry = Timer(const Duration(minutes: 30), () {
        if (_prepared != ready || !ref.mounted) return;
        _discard();
        state = UpdateUiState(
          status: UpdateStatus.available,
          info: info,
          message: 'Срок хранения истёк. Скачайте обновление ещё раз.',
        );
      });
      state = UpdateUiState(status: UpdateStatus.ready, info: info);
    } catch (error) {
      if (generation == _generation && ref.mounted) _failure(info, error);
    } finally {
      if (archive != null) await _cleanup(archive);
    }
  }

  Future<void> install() => _own(_runInstall);

  Future<void> _runInstall() async {
    if (_quitting) return;
    final info = state.info;
    final candidate = _prepared;
    if (!supportsInstall ||
        candidate == null ||
        info == null ||
        state.status != UpdateStatus.ready ||
        _committing) {
      return;
    }

    final guard = ref.read(restartGuardProvider);
    final busy = guard();
    if (busy != null) {
      state = UpdateUiState(
        status: UpdateStatus.ready,
        info: info,
        message: busy.hint,
      );
      return;
    }
    final generation = ++_generation;
    void requireCurrent() {
      if (generation != _generation || !ref.mounted) {
        throw StateError('Update cancelled');
      }
      final reason = guard();
      if (reason != null) throw _BusyInstallation(reason);
    }

    _expiry?.cancel();
    _prepared = null;
    state = UpdateUiState(status: UpdateStatus.installing, info: info);
    try {
      final installed = await currentVersion();
      requireCurrent();
      final zip = candidate.archive;
      if (await zip.length() != info.sizeBytes ||
          (await sha256.bind(zip.openRead()).single).toString() !=
              candidate.digest) {
        throw StateError('Archive changed after verification');
      }
      requireCurrent();
      await _apply(
        zip,
        info.version,
        installed,
        candidate.digest,
        requireCurrent,
      );
    } catch (error) {
      _committing = false;
      if (generation != _generation || !ref.mounted) return;
      if (error is _BusyInstallation) {
        state = UpdateUiState(
          status: UpdateStatus.available,
          info: info,
          message:
              '${error.blocker.hint}. Скачайте пакет повторно, когда будете готовы.',
        );
      } else {
        _failure(info, error);
      }
    } finally {
      await _cleanup(candidate.archive);
    }
  }

  void _failure(UpdateInfo info, Object error) {
    dlog('update failed: ${error.runtimeType}');
    state = UpdateUiState(
      status: UpdateStatus.error,
      info: info,
      message:
          error is _InsufficientUpdateSpace ||
              (error is FileSystemException &&
                  const {39, 112}.contains(error.osError?.errorCode))
          ? 'Недостаточно места для обновления. Освободите место и повторите.'
          : 'Не удалось подготовить обновление',
    );
  }

  Future<UpdateInfo?> _latestInfo(UpdateChannel ch) async {
    final client = HttpClient()..connectionTimeout = _ioTimeout;
    try {
      const pageSize = 100;
      UpdateInfo? selected;
      for (var page = 1; ; page++) {
        final req = await client.getUrl(
          Uri.parse('$_releasesApi?per_page=$pageSize&page=$page'),
        );
        req.headers.set('User-Agent', 'grchat-client');
        req.headers.set('Accept', 'application/vnd.github+json');
        final resp = await req.close().timeout(_ioTimeout);
        if (resp.statusCode != HttpStatus.ok) {
          throw HttpException('GitHub API ${resp.statusCode}');
        }
        final releases = jsonDecode(
          await resp.timeout(_ioTimeout).transform(utf8.decoder).join(),
        ) as List<dynamic>;
        final candidate = selectRelease(releases, ch);
        if (candidate != null && _comesBefore(selected, candidate)) {
          selected = candidate;
        }
        if (releases.length < pageSize) return selected;
      }
    } finally {
      client.close(force: true);
    }
  }

  static bool _comesBefore(UpdateInfo? selected, UpdateInfo candidate) {
    if (selected == null) return true;
    final next = ReleaseVersion.parse(candidate.version)!;
    final previous = ReleaseVersion.parse(selected.version)!;
    final order = next.compareTo(previous);
    if (order != 0) return order > 0;
    // Equal SemVer precedence never triggers an upgrade. If GitHub contains
    // aliases at that precedence, choose the highest declared PE build.
    return (int.tryParse(next.build ?? '') ?? -1) >
        (int.tryParse(previous.build ?? '') ?? -1);
  }

  /// Pick the highest installable release, independently of publication order.
  static UpdateInfo? selectRelease(
    Iterable<Object?> releases,
    UpdateChannel channel,
  ) {
    UpdateInfo? selected;
    for (final release in releases) {
      if (release is! Map || release['draft'] != false) continue;
      final tag = release['tag_name'];
      final assets = release['assets'];
      if (tag is! String || assets is! List) continue;
      final version = ReleaseVersion.parse(tag, tag: true);
      if (version == null ||
          !version.supportsWindowsPackage ||
          release['prerelease'] != version.isPrerelease ||
          (version.isPrerelease && channel == UpdateChannel.release)) {
        continue;
      }
      final zip = _findAsset(assets, tag, _assetName);
      final signature = _findAsset(assets, tag, '$_assetName.sig');
      if (zip == null || signature == null || zip.$2 > _maxArchiveBytes) {
        continue;
      }
      final candidate = UpdateInfo(
        version: version.text,
        tag: tag,
        url: zip.$1,
        sizeBytes: zip.$2,
        prerelease: version.isPrerelease,
        notes: releaseNotes(release['body']),
        sha256Url: _findAsset(assets, tag, '$_assetName.sha256')?.$1,
        sigUrl: signature.$1,
      );
      if (_comesBefore(selected, candidate)) selected = candidate;
    }
    return selected;
  }

  // Render as plain text in the application, never as links or HTML.
  static String releaseNotes(Object? value) {
    if (value is! String) return '';
    final safe = value
        .replaceAll(
          RegExp(r'[\x00-\x08\x0B\x0C\x0E-\x1F\x7F\u202A-\u202E\u2066-\u2069]'),
          '',
        )
        .trim();
    return safe.length <= 4096
        ? safe
        : '${String.fromCharCodes(safe.runes.take(4095))}…';
  }

  static (String, int)? _findAsset(
    List<dynamic> assets,
    String tag,
    String name,
  ) {
    final expectedPath = [
      'rafaelisraelyan',
      'grchat-releases',
      'releases',
      'download',
      tag,
      name,
    ];
    for (final asset in assets) {
      if (asset is! Map || asset['name'] != name) continue;
      final url = asset['browser_download_url'];
      final size = asset['size'];
      if (url is! String || size is! int || size <= 0) continue;
      final uri = Uri.tryParse(url);
      if (uri != null &&
          uri.scheme == 'https' &&
          uri.host == 'github.com' &&
          uri.userInfo.isEmpty &&
          uri.port == 443 &&
          uri.pathSegments.length == expectedPath.length &&
          Iterable<int>.generate(expectedPath.length)
              .every((i) => uri.pathSegments[i] == expectedPath[i])) {
        return (url, size);
      }
    }
    return null;
  }

  /// Trust gate before executing anything: the zip is unpacked over the
  /// install dir and relaunched, so a swapped file is a code-exec vector.
  ///
  /// 1. The Ed25519 signature must verify against the key baked into this
  ///    build. No signature, no key, malformed or wrong signature = refuse
  ///    (fail closed). A sha256 sidecar alone proves nothing: whoever can
  ///    replace the zip in the release can replace the sidecar too.
  /// 2. If a sha256 sidecar is present it must also match (corruption
  ///    check on top of the signature).
  Future<String?> _verify(File zip, UpdateInfo info) async {
    final pub = parseHex(updatePublicKeyHex, 32);
    if (pub == null) {
      dlog('update refused: no valid public key configured in this build');
      return null;
    }
    final sigUrl = info.sigUrl;
    if (sigUrl == null || sigUrl.isEmpty) {
      dlog('update refused: release has no .sig asset');
      return null;
    }
    final sig = parseHex(await _fetchText(sigUrl), 64);
    if (sig == null) {
      dlog('update refused: signature malformed');
      return null;
    }
    final shaUrl = info.sha256Url;
    return verifyArchive(
      zip,
      size: info.sizeBytes,
      signature: sig,
      publicKey: pub,
      sha256Sidecar: shaUrl == null ? null : await _fetchText(shaUrl),
    );
  }

  /// Verify both the declared artifact and its signing identity before staging.
  /// The verifier returns the digest to bind staging to the verified bytes.
  static Future<String?> verifyArchive(
    File zip, {
    required int size,
    required List<int> signature,
    required List<int> publicKey,
    String? sha256Sidecar,
  }) async {
    if (size <= 0 || size > _maxArchiveBytes || await zip.length() != size) {
      return null;
    }
    final bytes = await zip.readAsBytes();
    if (bytes.length != size ||
        !await verifySignature(
          data: bytes,
          signature: signature,
          publicKey: publicKey,
        )) {
      dlog('update refused: signature does not verify');
      return null;
    }
    final digest = sha256.convert(bytes).toString();
    if (sha256Sidecar != null) {
      final expected = sha256Sidecar.trim().split(RegExp(r'\s+')).first;
      if (!RegExp(r'^[0-9a-fA-F]{64}$').hasMatch(expected)) {
        dlog('update sha sidecar malformed');
        return null;
      }
      if (digest != expected.toLowerCase()) {
        dlog('update sha mismatch');
        return null;
      }
    }
    return digest;
  }

  /// Pure Ed25519 check (testable). False on any malformed input.
  static Future<bool> verifySignature({
    required List<int> data,
    required List<int> signature,
    required List<int> publicKey,
  }) async {
    if (publicKey.length != 32 || signature.length != 64) return false;
    try {
      return await cg.Ed25519().verify(
        data,
        signature: cg.Signature(
          signature,
          publicKey: cg.SimplePublicKey(
            publicKey,
            type: cg.KeyPairType.ed25519,
          ),
        ),
      );
    } catch (_) {
      return false;
    }
  }

  /// Hex string of exactly [bytes] bytes → bytes, else null. Pure.
  static List<int>? parseHex(String s, int bytes) {
    final h = s.trim().split(RegExp(r'\s+')).first;
    if (h.length != bytes * 2 || !RegExp(r'^[0-9a-fA-F]+$').hasMatch(h)) {
      return null;
    }
    return [
      for (var i = 0; i < h.length; i += 2)
        int.parse(h.substring(i, i + 2), radix: 16),
    ];
  }

  Future<String> _fetchText(String url) async {
    final client = HttpClient()..connectionTimeout = _ioTimeout;
    try {
      final req = await client.getUrl(Uri.parse(url));
      req.headers.set('User-Agent', 'grchat-client');
      final resp = await req.close().timeout(_ioTimeout);
      if (resp.statusCode != 200) {
        throw HttpException('HTTP ${resp.statusCode}');
      }
      final bytes = <int>[];
      await for (final chunk in resp.timeout(_ioTimeout)) {
        if (bytes.length + chunk.length > 4096) {
          throw const FormatException('Update sidecar is too large');
        }
        bytes.addAll(chunk);
      }
      return decodeSidecar(bytes);
    } finally {
      client.close(force: true);
    }
  }

  static String decodeSidecar(List<int> bytes) {
    // PowerShell 5.1 Out-File used UTF-16LE for the published v1.5.7 digest.
    final utf16 = bytes.length >= 2 && bytes[0] == 0xff && bytes[1] == 0xfe;
    if (!utf16) return utf8.decode(bytes).trim();
    if (bytes.length.isOdd) {
      throw const FormatException('Truncated UTF-16 sidecar');
    }
    return String.fromCharCodes([
      for (var i = 2; i < bytes.length; i += 2) bytes[i] | (bytes[i + 1] << 8),
    ]).trim();
  }

  Future<void> _download(
    String url,
    File dst,
    int total,
    void Function(double) onP,
  ) async {
    if (total <= 0 || total > _maxArchiveBytes) {
      throw const FormatException('Invalid archive size');
    }
    final client = HttpClient()..connectionTimeout = _ioTimeout;
    _activeDownload = client;
    try {
      final req = await client.getUrl(Uri.parse(url));
      req.headers.set('User-Agent', 'grchat-client');
      final resp = await req.close().timeout(_ioTimeout);
      if (resp.statusCode != 200) {
        throw HttpException('HTTP ${resp.statusCode}');
      }
      if (resp.contentLength >= 0 && resp.contentLength != total) {
        throw const FormatException('Unexpected archive length');
      }
      final file = await dst.open(mode: FileMode.write);
      var got = 0;
      try {
        await for (final chunk in resp.timeout(_ioTimeout)) {
          got += chunk.length;
          if (got > total) {
            throw const FormatException('Archive exceeds announced size');
          }
          await file.writeFrom(chunk);
          onP(got / total);
        }
        if (got != total) throw const FormatException('Incomplete archive');
      } finally {
        await file.close();
      }
    } finally {
      if (identical(_activeDownload, client)) _activeDownload = null;
      client.close(force: true);
    }
  }

  /// Stage and activate beside the install, retaining the previous directory.
  static String buildApplyScript({
    required int pid,
    required String zipPath,
    required String dir,
    required String exe,
    required String log,
    required String version,
    required String installedVersion,
    required String archiveSha256,
  }) {
    String literal(String value) => "'${value.replaceAll("'", "''")}'";
    final config = [
      r'param([switch]$StageOnly, [switch]$Recover, [switch]$DiscardStage)',
      '\$pid0 = $pid',
      '\$archive = ${literal(zipPath)}',
      '\$install = ${literal(dir)}',
      '\$entry = ${literal(exe)}',
      '\$applyLog = ${literal(log)}',
      '\$version = ${literal(version)}',
      '\$installedVersion = ${literal(installedVersion)}',
      '\$archiveSha256 = ${literal(archiveSha256)}',
    ].join('\n');
    return '$config\n'
        r'''
$ErrorActionPreference = 'Stop'
$tag = [IO.Path]::GetFileName([IO.Path]::GetDirectoryName($archive))
$stage = "$install.grchat-stage-$tag"
$backup = "$install.grchat-backup-$tag"
$failed = "$install.grchat-failed-$tag"
$lockPath = "$install.grchat-update.lock"
$stageManifest = Join-Path ([IO.Path]::GetDirectoryName($archive)) 'stage-digests.json'
$entryName = [IO.Path]::GetFileName($entry)
$activation = Join-Path ([IO.Path]::GetDirectoryName($archive)) 'activation.ok'

function Write-UpdateLog([string]$message) {
  try { Add-Content -LiteralPath $applyLog -Encoding UTF8 -Value ((Get-Date -Format o) + " $message") }
  catch { [Console]::Error.WriteLine('Could not write updater log') }
}

# The installation may be a mounted volume, and the archive can live on
# another drive. Query the actual staging parent, respecting the user's quota.
function Get-UpdateFreeBytes([string]$parent) {
  Add-Type -TypeDefinition @"
using System.Runtime.InteropServices;
public static class GrchatVolume {
  [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
  public static extern bool GetDiskFreeSpaceEx(string path, out ulong available,
      out ulong total, out ulong free);
}
"@
  [uint64]$available = 0
  [uint64]$total = 0
  [uint64]$free = 0
  if (![GrchatVolume]::GetDiskFreeSpaceEx($parent, [ref]$available, [ref]$total, [ref]$free)) {
    throw 'Could not query the installation volume'
  }
  return $available
}

function Test-CandidateVersion([string]$path) {
  $pe = [Diagnostics.FileVersionInfo]::GetVersionInfo($path)
  if ($version -match '^([0-9]+)\.([0-9]+)\.([0-9]+)(?:-[0-9A-Za-z.-]+)?\+([0-9]+)$') {
    return ($pe.ProductVersion -ceq $version -and
      $pe.FileMajorPart -eq [int]$Matches[1] -and
      $pe.FileMinorPart -eq [int]$Matches[2] -and
      $pe.FileBuildPart -eq [int]$Matches[3] -and
      $pe.FilePrivatePart -eq [int]$Matches[4])
  }
  # Earlier signed tags did not bind the numeric build suffix.
  return ($pe.ProductVersion -csplit '\+', 2)[0] -ceq $version
}

function Assert-StagedBundle {
  $candidate = Join-Path $stage $entryName
  foreach ($relative in @($entryName, 'flutter_windows.dll', 'data\icudtl.dat', 'data\app.so')) {
    if (!(Test-Path -LiteralPath (Join-Path $stage $relative) -PathType Leaf)) {
      throw "Missing required bundle entry: $relative"
    }
  }
  if (!(Test-Path -LiteralPath (Join-Path $stage 'data\flutter_assets') -PathType Container)) {
    throw 'Missing Flutter assets'
  }
  if (!(Test-CandidateVersion $candidate)) {
    throw 'Executable version does not match the release'
  }
}

function Get-StageDigests {
  $stageRoot = (Get-Item -LiteralPath $stage -Force).FullName
  $digests = foreach ($file in (Get-ChildItem -LiteralPath $stageRoot -File -Recurse | Sort-Object FullName)) {
    [ordered]@{
      path = $file.FullName.Substring($stageRoot.Length + 1)
      sha256 = (Get-FileHash -LiteralPath $file.FullName -Algorithm SHA256).Hash
    }
  }
  return (ConvertTo-Json -InputObject @($digests) -Compress)
}

function Assert-OriginalVersion([string]$path) {
  if ([Diagnostics.FileVersionInfo]::GetVersionInfo($path).ProductVersion -cne $installedVersion) {
    throw 'Installation changed since the update was authorized'
  }
}

function Get-InstallProcesses {
  $expectedEntry = [IO.Path]::GetFullPath($entry)
  Get-Process -Name ([IO.Path]::GetFileNameWithoutExtension($entryName)) -ErrorAction SilentlyContinue |
    Where-Object { $_.Path -and [IO.Path]::GetFullPath($_.Path) -ieq $expectedEntry }
}

function Wait-ForUpdatedWindow([Diagnostics.Process]$process) {
  $clock = [Diagnostics.Stopwatch]::StartNew()
  do {
    $process.Refresh()
    if ($process.HasExited) { throw 'Updated application exited during launch' }
    if ($clock.Elapsed.TotalSeconds -ge 4 -and
        $process.MainWindowHandle -ne [IntPtr]::Zero) {
      return
    }
    Start-Sleep -Milliseconds 150
  } while ($clock.Elapsed.TotalSeconds -lt 30)
  throw 'Updated application did not show a window'
}

function Remove-OwnedStage {
  if (!(Test-Path -LiteralPath $stage -PathType Container)) { return }
  $stageItem = Get-Item -LiteralPath $stage -Force
  # The provider resolves 8.3 names and dot segments in FullName. Resolve the
  # expected parent the same way before checking the deletion boundary.
  $installParent = Get-Item -LiteralPath ([IO.Path]::GetDirectoryName($install)) -Force
  if ($stageItem.Parent.FullName -ine $installParent.FullName -or
      $stageItem.Name -ine ([IO.Path]::GetFileName($install) + ".grchat-stage-$tag") -or
      ($stageItem.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
    throw 'Invalid staging directory'
  }
  Remove-Item -LiteralPath $stageItem.FullName -Recurse -Force
}

function Restore-Backup {
  if (!(Test-Path -LiteralPath $backup -PathType Container)) {
    Assert-OriginalVersion $entry
    return
  }
  Assert-OriginalVersion (Join-Path $backup $entryName)
  if (Test-Path -LiteralPath $install) {
    if (!(Test-CandidateVersion $entry)) { throw 'Active installation belongs to another update' }
    if (Get-InstallProcesses) { throw 'Close this installation before recovery' }
    [IO.Directory]::Move($install, $failed)
  }
  [IO.Directory]::Move($backup, $install)
  Write-UpdateLog 'ROLLBACK restored previous directory'
  Start-Process -FilePath $entry -WorkingDirectory $install -ErrorAction Stop
}

$exclusive = $null
$allowed = $false
$ownsStage = $false
$moved = $false
try {
  # A GUI application can inherit PowerShell 7's module path. Use the utility
  # module shipped with this powershell.exe for digest and JSON operations.
  Import-Module (Join-Path $PSHOME 'Modules\Microsoft.PowerShell.Utility\Microsoft.PowerShell.Utility.psd1')
  if ($DiscardStage) {
    $exclusive = [IO.File]::Open($lockPath, 'OpenOrCreate', 'ReadWrite', 'None')
    if (Test-Path -LiteralPath $backup) { throw 'Recovery must be completed before cleanup' }
    Remove-OwnedStage
    Write-UpdateLog 'CANCELLED discarded staged files'
    exit 0
  }
  if ($StageOnly) {
    if (Test-Path -LiteralPath $activation) { throw 'Activation already requested' }
    if (Test-Path -LiteralPath $stage) { throw 'Staging path already exists' }
    Assert-OriginalVersion $entry
    if ((Get-FileHash -LiteralPath $archive -Algorithm SHA256).Hash -ine $archiveSha256) {
      throw 'Signed archive changed before staging'
    }
    Write-UpdateLog 'STAGING extracting archive'
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $inputZip = [IO.Compression.ZipFile]::OpenRead($archive)
    try {
      $unpackedBytes = ($inputZip.Entries | Measure-Object -Property Length -Sum).Sum
      if ($inputZip.Entries.Count -gt 16384 -or $unpackedBytes -gt 1GB) {
        throw 'Bundle exceeds staging limits'
      }
    } finally { $inputZip.Dispose() }
    $parent = (Get-Item -LiteralPath ([IO.Path]::GetDirectoryName($install)) -Force).FullName
    $available = Get-UpdateFreeBytes $parent
    if ($available -lt $unpackedBytes) {
      Write-UpdateLog "INSUFFICIENT SPACE required=$unpackedBytes available=$available"
      exit 112
    }
    [IO.Directory]::CreateDirectory($stage) | Out-Null
    $ownsStage = $true
    [IO.Compression.ZipFile]::ExtractToDirectory($archive, $stage)
    if ((Get-FileHash -LiteralPath $archive -Algorithm SHA256).Hash -ine $archiveSha256) {
      throw 'Signed archive changed during staging'
    }
    Write-UpdateLog 'STAGING validating bundle'
    Assert-StagedBundle
    [IO.File]::WriteAllText($stageManifest, (Get-StageDigests))
    Write-UpdateLog 'STAGED validated candidate'
    exit 0
  }

  if ($Recover) {
    $exclusive = [IO.File]::Open($lockPath, 'OpenOrCreate', 'ReadWrite', 'None')
    Restore-Backup
    exit 0
  }

  # The launcher can start before the app has performed its last busy check.
  # Wait without taking the installation lock so -DiscardStage can always run.
  # A subsequent process exit alone is never permission to install.
  Write-UpdateLog 'WAITING for application approval'
  $waiting = [Diagnostics.Stopwatch]::StartNew()
  while (!(Test-Path -LiteralPath $activation -PathType Leaf)) {
    if (!(Test-Path -LiteralPath $stage -PathType Container) -or
        !(Get-Process -Id $pid0 -ErrorAction SilentlyContinue) -or
        $waiting.ElapsedMilliseconds -ge 20000) { break }
    Start-Sleep -Milliseconds 50
  }
  # Check again in case approval and process exit happened together.
  if (!(Test-Path -LiteralPath $activation -PathType Leaf)) {
    Write-UpdateLog 'CANCELLED application did not authorize activation'
    exit 3
  }
  $exclusive = [IO.File]::Open($lockPath, 'OpenOrCreate', 'ReadWrite', 'None')
  # Delete under the lock. A second launcher cannot reuse this permission.
  Remove-Item -LiteralPath $activation -ErrorAction Stop
  $allowed = $true
  Assert-StagedBundle
  Assert-OriginalVersion $entry
  $authorizedFiles = [IO.File]::ReadAllText($stageManifest)
  if ($authorizedFiles -cne (Get-StageDigests)) {
    throw 'Staged files changed before activation'
  }
  try { Wait-Process -Id $pid0 -Timeout 20 -ErrorAction Stop }
  catch {
    if (Get-Process -Id $pid0 -ErrorAction SilentlyContinue) { throw 'Application is still running' }
  }
  # A separate instance may have an active call, recording or upload. Give
  # instances already exiting a bounded grace period, without asking any
  # other window to close. Recheck the installation path before the swap.
  $drain = [Diagnostics.Stopwatch]::StartNew()
  while (Get-InstallProcesses) {
    if ($drain.ElapsedMilliseconds -ge 5000) {
      throw 'Another instance is still using the installation'
    }
    Start-Sleep -Milliseconds 100
  }
  # Repeat both checks after waiting, against the snapshot held in memory.
  Assert-OriginalVersion $entry
  Assert-StagedBundle
  if ($authorizedFiles -cne (Get-StageDigests)) {
    throw 'Staged files changed while waiting for the application'
  }
  if (Get-InstallProcesses) { throw 'Another instance is still using the installation' }
  $started = $null
  try {
    [IO.Directory]::Move($install, $backup)
    $moved = $true
    [IO.Directory]::Move($stage, $install)
    $started = Start-Process -FilePath $entry -WorkingDirectory $install -PassThru -ErrorAction Stop
    Wait-ForUpdatedWindow $started
    Write-UpdateLog "OK retained previous version at $backup"
  } catch {
    Write-UpdateLog ('ACTIVATION FAILED ' + $_.Exception.GetType().Name)
    if ($started -and !$started.HasExited) {
      if (!$started.CloseMainWindow() -or !$started.WaitForExit(5000)) {
        throw 'Updated process holds files, backup retained for recovery'
      }
    }
    if ($moved) { Restore-Backup }
    throw
  }
} catch {
  Write-UpdateLog ('UPDATE FAILED ' + $_.Exception.GetType().Name + ' (' + $_.FullyQualifiedErrorId + ')')
  Write-UpdateLog ('DETAIL ' + $_.Exception.Message)
  if ($ownsStage) {
    try { Remove-OwnedStage }
    catch { Write-UpdateLog ('Could not remove incomplete staging directory: ' + $_.Exception.Message) }
  }
  # Windows reports ERROR_HANDLE_DISK_FULL (39) or ERROR_DISK_FULL (112).
  if ($StageOnly -and ($_.Exception.GetBaseException().HResult -band 0xffff) -in 39, 112) {
    exit 112
  }
  if ($allowed -and !$moved -and
      (Test-Path -LiteralPath $entry -PathType Leaf)) {
    $alreadyRunning = Get-InstallProcesses
    if (!$alreadyRunning) {
      try { Start-Process -FilePath $entry -WorkingDirectory $install -ErrorAction Stop }
      catch { Write-UpdateLog 'Could not restart previous installation' }
    }
  }
  exit 1
} finally {
  if ($allowed) {
    Remove-Item -LiteralPath $archive -Force -ErrorAction SilentlyContinue
  }
  if ($exclusive) { $exclusive.Dispose() }
}
''';
  }

  /// Daemonize argv for the updater script. Pure (testable).
  ///
  /// Two hard-won rules live here:
  /// - launch goes through `cmd /c start`: Dart's detached children never
  ///   execute on this setup (proven by spawn probes), while a `start`ed
  ///   grandchild provably survives the parent exit;
  /// - the script path stays BARE: Dart quotes argv with spaces itself,
  ///   and pre-quoted paths get mangled into `"""..."""`, which kills the
  ///   launch silently (proven by the sim: quoted died, bare lived).
  static List<String> updaterArgv(String scriptPath) => [
    '/c',
    'start',
    '""',
    'powershell.exe',
    '-NoProfile',
    '-ExecutionPolicy',
    'RemoteSigned',
    '-WindowStyle',
    'Hidden',
    '-File',
    scriptPath,
  ];

  Future<void> _apply(
    File zip,
    String version,
    String installedVersion,
    String digest,
    void Function() requireCurrent,
  ) async {
    final candidate = ReleaseVersion.parse(version)!;
    final installed = ReleaseVersion.parse(installedVersion);
    if (installed == null || candidate.compareTo(installed) <= 0) {
      throw StateError('Update is no longer newer');
    }
    final exe = Platform.resolvedExecutable;
    final dir = File(exe).parent.path;
    final tmpDir = zip.parent.path;
    final script = File('$tmpDir\\apply.ps1');
    final log = '$tmpDir\\apply.log';
    final body = buildApplyScript(
      pid: pid,
      zipPath: zip.path,
      dir: dir,
      exe: exe,
      log: log,
      version: version,
      installedVersion: installedVersion,
      archiveSha256: digest,
    );
    // Windows PowerShell 5.1 requires the BOM for a UTF-8 script with
    // non-ASCII installation paths.
    await script.writeAsString('\uFEFF$body', flush: true);
    Future<ProcessResult> runScript(String mode) =>
        Process.run('powershell.exe', [
          '-NoProfile',
          '-ExecutionPolicy',
          'RemoteSigned',
          '-File',
          script.path,
          mode,
        ], workingDirectory: tmpDir);
    requireCurrent();
    final stage = await runScript('-StageOnly');
    if (stage.exitCode == 112) throw const _InsufficientUpdateSpace();
    if (stage.exitCode != 0) {
      throw StateError('Update staging failed. Details in $log');
    }
    try {
      requireCurrent();
      // Release decoder resources and any temporary short-path copies before
      // exiting. A new play, call or transfer during teardown cancels restart.
      await ref.read(mediaPlaybackProvider.notifier).stop();
      requireCurrent();
      if (ref.read(mediaPlaybackProvider).phase != MediaPlaybackPhase.idle) {
        throw const _BusyInstallation(RestartBlocker.transfer);
      }
      _committing = true;
      dlog('update staged $version, recovery script=${script.path}');
      final process = await Process.start(
        'cmd.exe',
        updaterArgv(script.path),
        workingDirectory: tmpDir,
      );
      if (await process.exitCode != 0) {
        throw StateError('Could not launch installer');
      }
      // The launcher can yield to a call, capture or transfer. Never force
      // an exit if the window became busy while spawning the process.
      requireCurrent();
      if (ref.read(mediaPlaybackProvider).phase != MediaPlaybackPhase.idle) {
        throw const _BusyInstallation(RestartBlocker.transfer);
      }
      // No await or event-loop turn between the last check, granting permission
      // for this unique staging attempt, and exiting the application.
      File.fromUri(zip.parent.uri.resolve('activation.ok'))
          .createSync(exclusive: true);
    } catch (_) {
      final cleanup = await runScript('-DiscardStage');
      if (cleanup.exitCode != 0) {
        dlog('update staging cleanup failed. Details in $log');
      }
      rethrow;
    }
    exit(0);
  }
}

final class _InsufficientUpdateSpace implements Exception {
  const _InsufficientUpdateSpace();
}

final updateCenterProvider = NotifierProvider<UpdateCenter, UpdateUiState>(
  UpdateCenter.new,
);

final updateChannelProvider = FutureProvider<UpdateChannel>((ref) async {
  final prefs = await SharedPreferences.getInstance();
  return (prefs.getString('update_channel') ?? 'release') == 'beta'
      ? UpdateChannel.beta
      : UpdateChannel.release;
});
