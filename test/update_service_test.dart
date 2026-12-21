import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:grchat_client/src/update/release_version.dart';
import 'package:grchat_client/src/update/update_service.dart';

/// The release gate: what counts as newer, and what a tag parses to.
/// A wrong answer here either hides a release or pushes a downgrade through
/// the auto-install path, so the table is explicit.
void main() {
  group('release tag parsing', () {
    test('strict SemVer tag preserves prerelease and build metadata', () {
      expect(
        ReleaseVersion.parse('v1.1.1-beta.1+3', tag: true)?.text,
        '1.1.1-beta.1+3',
      );
      expect(ReleaseVersion.parse('v2.0.0', tag: true)?.text, '2.0.0');
      for (final tag in [
        'garbage',
        '',
        'release-2.0.0',
        'v2.00.0',
        '1.1.1-beta.02',
        'v2.0.0\n',
        '2.0.0-',
        '2.0.0+',
      ]) {
        expect(ReleaseVersion.parse(tag, tag: true), isNull, reason: tag);
      }
      expect(
        ReleaseVersion.parse('2.0.0+non-numeric')?.supportsWindowsPackage,
        isFalse,
      );
      expect(
        ReleaseVersion.parse('2.0.0+65536')?.supportsWindowsPackage,
        isFalse,
      );
    });
  });

  group('newer-than check', () {
    int compare(String a, String b) =>
        ReleaseVersion.parse(a)!.compareTo(ReleaseVersion.parse(b)!);
    test('patch and minor bumps are newer', () {
      expect(compare('1.1.1', '1.1.0'), greaterThan(0));
      expect(compare('1.2.0', '1.1.9'), greaterThan(0));
      expect(compare('2.0.0', '1.9.9'), greaterThan(0));
    });

    test('same or older is not newer, even if the build metadata differs', () {
      expect(compare('1.1.0', '1.1.0'), 0);
      expect(compare('1.1.0+42', '1.1.0+3'), 0);
      expect(compare('1.1.0', '1.1.1'), lessThan(0));
      expect(compare('1.1.10', '1.1.9'), greaterThan(0));
      expect(compare('1.1.9', '1.1.10'), lessThan(0));
    });

    test('prerelease progression follows SemVer precedence', () {
      const versions = [
        '1.0.0-alpha',
        '1.0.0-alpha.1',
        '1.0.0-alpha.beta',
        '1.0.0-beta',
        '1.0.0-beta.1',
        '1.0.0-beta.2',
        '1.0.0-beta.11',
        '1.0.0-beta.999999999999999999999',
        '1.0.0-rc.1',
        '1.0.0',
      ];
      for (var i = 1; i < versions.length; i++) {
        expect(compare(versions[i], versions[i - 1]), greaterThan(0));
      }
      expect(compare('1.0.0', '1.1.0-beta.2'), lessThan(0));
    });
  });

  test('release selection uses channel, package metadata and precedence', () {
    Map<String, Object> release(
      String tag, {
      bool beta = false,
      bool signed = true,
      bool draft = false,
    }) => {
      'tag_name': tag,
      'prerelease': beta,
      'draft': draft,
      'assets': [
        for (final filename in [
          'grchat_client-windows.zip',
          if (signed) 'grchat_client-windows.zip.sig',
        ])
          {
            'name': filename,
            'browser_download_url':
                'https://github.com/rafaelisraelyan/grchat-releases/releases/download/$tag/$filename',
            'size': 100,
          },
      ],
    };
    final releases = [
      release('v1.5.11-beta.1+1', beta: true),
      release('v1.4.0'),
      release('v9.0.0', signed: false),
      release('v9.1.0', draft: true),
      release('v1.5.10+3'),
      release('v1.5.11-beta.2+2', beta: true),
      release('v9.8.0-beta.1'),
      release('v9.9.0+too-big-for-pe'),
    ];
    for (final list in [releases, releases.reversed]) {
      expect(
        UpdateCenter.selectRelease(list, UpdateChannel.release)?.version,
        '1.5.10+3',
      );
      expect(
        UpdateCenter.selectRelease(list, UpdateChannel.beta)?.version,
        '1.5.11-beta.2+2',
      );
    }
    releases.add(release('v1.5.11+3'));
    expect(
      UpdateCenter.selectRelease(releases, UpdateChannel.beta)?.version,
      '1.5.11+3',
    );
    // Aliases of the same SemVer version can be split across GitHub pages.
    // Prefer the highest valid PE build, without making it an upgrade.
    final aliases = [
      release('v1.5.11'),
      release('v1.5.11+3'),
      release('v1.5.11+65535'),
      release('v1.5.11+65536'),
      release('v65536.0.0+1'),
      release('v1.5.12+001'),
    ];
    for (final listing in [aliases, aliases.reversed]) {
      for (final channel in UpdateChannel.values) {
        final selected = UpdateCenter.selectRelease(listing, channel)!;
        expect(selected.version, '1.5.11+65535');
        expect(
          ReleaseVersion.parse(selected.version)!
              .compareTo(ReleaseVersion.parse('1.5.11+3')!),
          0,
        );
      }
    }
  });

  /// The trust gate: an update installs only with a valid Ed25519 signature
  /// from the baked-in key. Everything malformed must fail closed.
  group('update signature', () {
    final data = utf8.encode('fake zip bytes');

    Future<(List<int> pub, List<int> sig)> signed(List<int> payload) async {
      final algo = Ed25519();
      final kp = await algo.newKeyPair();
      final pub = (await kp.extractPublicKey()).bytes;
      final sig = await algo.sign(payload, keyPair: kp);
      return (pub, sig.bytes);
    }

    test('valid signature verifies', () async {
      final (pub, sig) = await signed(data);
      expect(
        await UpdateCenter.verifySignature(
          data: data,
          signature: sig,
          publicKey: pub,
        ),
        isTrue,
      );
    });

    test('tampered data is rejected', () async {
      final (pub, sig) = await signed(data);
      expect(
        await UpdateCenter.verifySignature(
          data: utf8.encode('evil zip bytes'),
          signature: sig,
          publicKey: pub,
        ),
        isFalse,
      );
    });

    test('signature from another key is rejected', () async {
      final (_, sig) = await signed(data);
      final (otherPub, _) = await signed(data);
      expect(
        await UpdateCenter.verifySignature(
          data: data,
          signature: sig,
          publicKey: otherPub,
        ),
        isFalse,
      );
    });

    test('malformed lengths fail closed, never throw', () async {
      expect(
        await UpdateCenter.verifySignature(
          data: data,
          signature: [1, 2, 3],
          publicKey: List.filled(32, 0),
        ),
        isFalse,
      );
      expect(
        await UpdateCenter.verifySignature(
          data: data,
          signature: List.filled(64, 0),
          publicKey: [1],
        ),
        isFalse,
      );
    });

    test('hex parsing is strict', () {
      expect(UpdateCenter.parseHex('00ff', 2), [0, 255]);
      expect(UpdateCenter.parseHex('00ff\n', 2), [0, 255]);
      expect(UpdateCenter.parseHex('00ff', 3), isNull);
      expect(UpdateCenter.parseHex('zz', 1), isNull);
      expect(
        UpdateCenter.parseHex('', 32),
        isNull,
        reason: 'empty key constant = signing not configured',
      );
    });

    test('published PowerShell UTF-16LE digest is decoded', () {
      const checksumText = 'a12623d01e35d651\r\n';
      final legacy = [
        0xff,
        0xfe,
        for (final char in checksumText.codeUnits) ...[char, 0],
      ];
      expect(UpdateCenter.decodeSidecar(legacy), checksumText.trim());
      expect(
        UpdateCenter.decodeSidecar(utf8.encode(checksumText)),
        checksumText.trim(),
      );
      expect(
        () => UpdateCenter.decodeSidecar([...legacy, 0]),
        throwsFormatException,
      );
    });

    test(
      'download size, Ed25519 and sidecar all bind the staged archive',
      () async {
        final temp = await Directory.systemTemp.createTemp(
          'grchat-update-signature',
        );
        final archive = File.fromUri(temp.uri.resolve('update.zip'));
        addTearDown(() async {
          await archive.delete();
          await temp.delete();
        });
        await archive.writeAsBytes(data);
        final (pub, sig) = await signed(data);
        final digest = sha256.convert(data).toString();
        Future<String?> verify(int size, List<int> signature, String sidecar) =>
            UpdateCenter.verifyArchive(
              archive,
              size: size,
              signature: signature,
              publicKey: pub,
              sha256Sidecar: sidecar,
            );
        expect(await verify(data.length, sig, '$digest update.zip'), digest);
        expect(await verify(data.length + 1, sig, digest), isNull);
        expect(await verify(data.length, sig, '0' * 64), isNull);
        expect(await verify(data.length, List.filled(64, 0), digest), isNull);
      },
    );
  });

  /// The apply script template: rendered paths in, no Dart-interpolation
  /// accidents, and the full resilient chain (sibling kill, logged
  /// expand, restart). A broken template means a dead client with no
  /// trace — exactly the silent 1.4.0 and 1.5.1 failures.
  group('apply script', () {
    String script() => UpdateCenter.buildApplyScript(
      pid: 1234,
      zipPath: r'C:\T\grchat_updX\update.zip',
      dir: r'C:\App\Release',
      exe: r'C:\App\Release\grchat_client.exe',
      log: r'C:\T\grchat_updX\apply.log',
      version: '1.5.11',
      installedVersion: '1.5.10+3',
      archiveSha256: '1' * 64,
    );

    test('bakes in runtime values, keeps PowerShell vars literal', () {
      final s = script();
      expect(s, contains(r'$pid0 = 1234'));
      expect(s, contains(r'C:\T\grchat_updX\update.zip'));
      expect(s, contains(r'C:\App\Release\grchat_client.exe'));
      expect(s, contains(r'C:\T\grchat_updX\apply.log'));
      // No un-rendered Dart interpolation leftovers.
      expect(s, contains(r"$version = '1.5.11'"));
      expect(s, contains(r'$StageOnly'));
    });

    test('stages before activation and preserves rollback', () {
      final s = script();
      expect(s, contains('Wait-Process -Id \$pid0'));
      expect(s, contains('Get-InstallProcesses'));
      expect(s, contains('CloseMainWindow'));
      expect(s, isNot(contains(r'$process.CloseMainWindow()')));
      expect(s, contains(r'$started.CloseMainWindow()'));
      expect(s, contains('while (Get-InstallProcesses)'));
      expect(s, contains(r'$drain.ElapsedMilliseconds -ge 5000'));
      final afterWait = s.substring(
        s.indexOf('while (Get-InstallProcesses)'),
        s.indexOf(r'[IO.Directory]::Move($install, $backup)'),
      );
      expect(afterWait, contains(r'Assert-OriginalVersion $entry'));
      expect(afterWait, contains(r'$authorizedFiles -cne (Get-StageDigests)'));
      expect(s, contains('Assert-StagedBundle'));
      expect(s, contains('Restore-Backup'));
      expect(s, contains(r'[IO.Directory]::Move($install, $backup)'));
      expect(s, contains(r'[IO.Directory]::Move($stage, $install)'));
      expect(
        s,
        contains(
          r'[IO.Compression.ZipFile]::ExtractToDirectory($archive, $stage)',
        ),
      );
      expect(s, contains('System.IO.Compression.FileSystem'));
      expect(s, contains('-ErrorAction Stop'));
      expect(s, contains('Start-Process'));
      expect(s, contains('-WorkingDirectory'));
      expect(s, contains('apply.log'));
    });

    test(
      'launcher consumes final approval before staging can be activated',
      () {
        final s = script();
        expect(s, contains(r'[ordered]@{'));
        final wait = s.indexOf('WAITING for application approval');
        final cancel = s.indexOf('did not authorize activation');
        final lock = s.indexOf(r'$exclusive = [IO.File]::Open', wait);
        final approval = s.indexOf(
          r'Remove-Item -LiteralPath $activation -ErrorAction Stop',
        );
        final swap = s.indexOf(r'[IO.Directory]::Move($install, $backup)');
        expect(wait, greaterThan(0));
        expect(cancel, greaterThan(wait));
        expect(lock, greaterThan(cancel));
        expect(approval, greaterThan(lock));
        expect(swap, greaterThan(approval));
      },
    );

    test('balanced braces', () {
      final s = script();
      int depth = 0;
      for (final c in s.split('')) {
        if (c == '{') depth++;
        if (c == '}') depth--;
        expect(depth, greaterThanOrEqualTo(0));
      }
      expect(depth, 0);
    });
  });

  /// The spawn chain: cmd/start daemonize (detached children never run
  /// here), and the script path goes through BARE — pre-quoting mangles
  /// it into `"""..."""` and the launch dies silently.
  group('updater argv', () {
    test('cmd start chain with a bare script path', () {
      final argv = UpdateCenter.updaterArgv(r'C:\T\grchat_updX\apply.ps1');
      expect(argv.first, '/c');
      expect(argv, contains('start'));
      expect(argv, contains('powershell.exe'));
      // The -File argument goes through bare (the empty "" is start's
      // window title and stays).
      expect(argv.last, r'C:\T\grchat_updX\apply.ps1');
      expect(argv.last.contains('"'), isFalse);
    });

    test('paths with spaces stay bare (Dart quotes them)', () {
      final argv = UpdateCenter.updaterArgv(r'C:\My Dir\apply.ps1');
      expect(argv.last, r'C:\My Dir\apply.ps1');
    });
  });
}
