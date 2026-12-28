import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:grchat_client/src/update/update_service.dart';

Future<ProcessResult> powerShell(String script, List<String> args) =>
    Process.run(
      const bool.fromEnvironment('GRCHAT_TEST_PWSH7') &&
              !script.endsWith('fixture.ps1')
          ? 'pwsh.exe'
          : 'powershell.exe',
      [
        '-NoProfile',
        '-ExecutionPolicy',
        'RemoteSigned',
        '-File',
        script,
        ...args,
      ],
      workingDirectory: File(script).parent.path,
    );

// The waiting launcher and -DiscardStage append to the same diagnostic log.
// Retry only Windows ERROR_SHARING_VIOLATION, never the update operation.
Future<String> readApplyLog(File file) async {
  for (var attempt = 0; ; attempt++) {
    try {
      return await file.readAsString();
    } on FileSystemException catch (error) {
      if (error.osError?.errorCode != 32 || attempt >= 20) rethrow;
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
  }
}

void main() {
  test(
    'Windows update fixtures stage safely and restore a failed launch',
    () async {
      final root = await Directory.systemTemp.createTemp('grchat-r1-updater-');
      addTearDown(() async {
        // The successful fixture leaves its window open across the startup check.
        // Windows keeps its EXE and working directory open until it exits.
        final deadline = DateTime.now().add(const Duration(seconds: 6));
        while (await root.exists()) {
          try {
            await root.delete(recursive: true);
          } on PathAccessException {
            if (DateTime.now().isAfter(deadline)) rethrow;
            await Future<void>.delayed(const Duration(milliseconds: 100));
          }
        }
      });
      String path(String relative) => '${root.path}\\$relative';
      const install = 'Тест установки';
      const exe = 'grchat_client.exe';
      final fixture = await File(path('fixture.ps1')).writeAsString(r'''
param($Root,$Install)
$ErrorActionPreference = 'Stop'
$old = Join-Path $Root $Install
$new = Join-Path $Root 'bundle'
New-Item -ItemType Directory -Path $old, (Join-Path $new 'data\flutter_assets') | Out-Null
$source = @"
using System.Reflection;
[assembly: AssemblyFileVersion("2.0.0.1")]
[assembly: AssemblyInformationalVersion("2.0.0-beta.1+1")]
public static class PreviousBuild { public static void Main() {} }
"@
Add-Type -TypeDefinition $source -OutputType WindowsApplication -OutputAssembly (Join-Path $old 'grchat_client.exe')
$source = @"
using System.Reflection;
[assembly: AssemblyFileVersion("2.0.0.2")]
[assembly: AssemblyInformationalVersion("2.0.0-beta.2+2")]
public static class FailedBuild { public static int Main() { return 9; } }
"@
Add-Type -TypeDefinition $source -OutputType WindowsApplication -OutputAssembly (Join-Path $new 'grchat_client.exe')
Set-Content -LiteralPath (Join-Path $old 'old.marker') -Value 'previous installation'
Set-Content -LiteralPath (Join-Path $new 'flutter_windows.dll') -Value 'fixture'
Set-Content -LiteralPath (Join-Path $new 'data\icudtl.dat') -Value 'fixture'
Set-Content -LiteralPath (Join-Path $new 'data\app.so') -Value 'fixture'
Set-Content -LiteralPath (Join-Path $new 'data\flutter_assets\fixture') -Value 'fixture'
foreach ($attempt in @('valid', 'missing', 'corrupt', 'mismatch', 'cancel', 'interrupted', 'tampered', 'headless', 'beta', 'stable')) {
  New-Item -ItemType Directory -Path (Join-Path $Root $attempt) | Out-Null
}
Compress-Archive -Path (Join-Path $new '*') -DestinationPath (Join-Path $Root 'valid\update.zip')
foreach ($attempt in @('mismatch', 'cancel', 'interrupted', 'tampered')) {
  Copy-Item -LiteralPath (Join-Path $Root 'valid\update.zip') -Destination (Join-Path $Root "$attempt\update.zip")
}
Compress-Archive -Path (Join-Path $new 'data') -DestinationPath (Join-Path $Root 'missing\update.zip')
Set-Content -LiteralPath (Join-Path $Root 'corrupt\update.zip') -Value 'not an archive'
$source = @"
using System.Reflection;
[assembly: AssemblyFileVersion("2.0.0.2")]
[assembly: AssemblyInformationalVersion("2.0.0-beta.2+2")]
public static class HeadlessBuild { public static void Main() { System.Threading.Thread.Sleep(5000); } }
"@
$runner = Join-Path $new 'grchat_client.exe'
Remove-Item -LiteralPath $runner
Add-Type -TypeDefinition $source -OutputType WindowsApplication -OutputAssembly $runner
Compress-Archive -Path (Join-Path $new '*') -DestinationPath (Join-Path $Root 'headless\update.zip')
$source = @"
using System;
using System.Reflection;
using System.Windows.Forms;
[assembly: AssemblyFileVersion("2.0.0.2")]
[assembly: AssemblyInformationalVersion("2.0.0-beta.2+2")]
public static class BetaBuild {
  [STAThread] public static void Main() {
    using (var window = new Form { Text = "GRChat Update Fixture" })
    using (var timer = new Timer { Interval = 100 }) {
      var root = System.IO.Directory.GetParent(Application.StartupPath).FullName;
      var busy = System.IO.Path.Combine(root, "fixture.busy");
      var start = DateTime.UtcNow;
      window.FormClosing += (sender, args) => {
        if (System.IO.File.Exists(busy)) {
          System.IO.File.WriteAllText(System.IO.Path.Combine(root, "unexpected-close"), "closed");
        }
      };
      timer.Tick += (sender, args) => {
        var elapsed = (DateTime.UtcNow - start).TotalSeconds;
        if (elapsed > 30 || (elapsed > 6 && !System.IO.File.Exists(busy))) window.Close();
      };
      timer.Start();
      Application.Run(window);
    }
  }
}
"@
Remove-Item -LiteralPath $runner
Add-Type -TypeDefinition $source -ReferencedAssemblies 'System.dll','System.Windows.Forms.dll','System.Drawing.dll' -OutputType WindowsApplication -OutputAssembly $runner
Compress-Archive -Path (Join-Path $new '*') -DestinationPath (Join-Path $Root 'beta\update.zip')
$source = $source.Replace('2.0.0.2', '2.0.0.3').Replace('2.0.0-beta.2+2', '2.0.0+3').Replace('BetaBuild', 'StableBuild')
Remove-Item -LiteralPath $runner
Add-Type -TypeDefinition $source -ReferencedAssemblies 'System.dll','System.Windows.Forms.dll','System.Drawing.dll' -OutputType WindowsApplication -OutputAssembly $runner
Compress-Archive -Path (Join-Path $new '*') -DestinationPath (Join-Path $Root 'stable\update.zip')
''');
      final setup = await powerShell(fixture.path, [root.path, install]);
      expect(setup.exitCode, 0, reason: '${setup.stderr}');
      final signing = Ed25519();
      final key = await signing.newKeyPair();
      final public = (await key.extractPublicKey()).bytes;
      Future<String> updater(
        String id, {
        String version = '2.0.0-beta.2+2',
        String installed = '2.0.0-beta.1+1',
        String? installPath,
        int ownerPid = 2147483647,
      }) async {
        final script = File(path('$id\\apply.ps1'));
        final zip = File(path('$id\\update.zip'));
        final bytes = await zip.readAsBytes();
        final signature = (await signing.sign(bytes, keyPair: key)).bytes;
        final digest = await UpdateCenter.verifyArchive(
          zip,
          size: bytes.length,
          signature: signature,
          publicKey: public,
          sha256Sidecar: sha256.convert(bytes).toString(),
        );
        expect(digest, isNotNull, reason: id);
        final directory = installPath ?? path(install);
        final body = UpdateCenter.buildApplyScript(
          pid: ownerPid,
          zipPath: zip.path,
          dir: directory,
          exe: '$directory\\$exe',
          log: path('$id\\apply.log'),
          version: version,
          installedVersion: installed,
          archiveSha256: digest!,
        );
        await script.writeAsString('\uFEFF$body');
        return script.path;
      }

      File permit(String script) =>
          File.fromUri(File(script).parent.uri.resolve('activation.ok'));
      Future<ProcessResult> authorize(String script) async {
        final marker = permit(script);
        await marker.create(exclusive: true);
        final result = await powerShell(script, []);
        expect(
          await marker.exists(),
          isFalse,
          reason: 'approval must be single-use',
        );
        return result;
      }

      final previous = File(path('$install\\old.marker'));
      Future<String> runCheck(
        String script,
        List<String> options,
        int code,
      ) async {
        final result = options.isEmpty
            ? await authorize(script)
            : await powerShell(script, options);
        final log = File.fromUri(File(script).parent.uri.resolve('apply.log'));
        final contents = await log.exists() ? await readApplyLog(log) : '';
        expect(
          result.exitCode,
          code,
          reason: '$script $options\n${result.stderr}\n$contents',
        );
        return contents;
      }

      // PowerShell resolves the configured parent spelling differently from
      // DirectoryName, both for dot segments and short Windows paths.
      final aliasedInstall = path('bundle\\..\\$install');
      for (final id in ['missing', 'corrupt']) {
        final script = await updater(id, installPath: aliasedInstall);
        final log = await runCheck(script, ['-StageOnly'], 1);
        expect(previous.existsSync(), isTrue, reason: '$id\n$log');
        expect(
          Directory(path('$install.grchat-stage-$id')).existsSync(),
          isFalse,
          reason: '$id left a rejected stage behind\n$log',
        );
      }
      final mismatch = await updater('mismatch', version: '2.0.0-beta.3+2');
      await runCheck(mismatch, ['-StageOnly'], 1);
      expect(previous.existsSync(), isTrue);

      final cancel = await updater(
        'cancel',
        installPath: aliasedInstall,
        ownerPid: pid,
      );
      // Simulate a full destination volume without filling a developer's disk.
      // Keep all production checks intact, including the archive digest.
      final limited = File(path('cancel\\limited.ps1'));
      final body = await File(cancel).readAsString();
      expect(body, contains(r'$available = Get-UpdateFreeBytes $parent'));
      await limited.writeAsString(
        '\uFEFF${body.replaceFirst(r'$available = Get-UpdateFreeBytes $parent', r'$available = 1')}',
      );
      final refused = await runCheck(limited.path, ['-StageOnly'], 112);
      expect(refused, contains('INSUFFICIENT SPACE'));
      expect(previous.existsSync(), isTrue);
      expect(
        Directory(path('$install.grchat-stage-cancel')).existsSync(),
        isFalse,
      );
      // Inject two Windows disk-full HRESULTs after a partial write in the
      // test copy only. Neither case may damage the old install or block retry.
      const extract =
          r'[IO.Compression.ZipFile]::ExtractToDirectory($archive, $stage)';
      expect(body, contains(extract));
      for (final code in [112, 39]) {
        final fault = File(path('cancel\\extract-$code.ps1'));
        final partial =
            r'''
    [IO.File]::WriteAllText((Join-Path $stage 'partial.dat'), 'incomplete')
    throw [IO.IOException]::new('test-volume-full', '''
            '${-2147024896 + code})';
        await fault.writeAsString(
          '\uFEFF${body.replaceFirst(extract, partial)}',
        );
        final failure = await runCheck(fault.path, ['-StageOnly'], 112);
        expect(failure, contains('test-volume-full'));
        expect(previous.existsSync(), isTrue);
        expect(
          Directory(path('$install.grchat-stage-cancel')).existsSync(),
          isFalse,
        );
      }
      await runCheck(cancel, ['-StageOnly'], 0);
      final digests = jsonDecode(
        await File(path('cancel\\stage-digests.json')).readAsString(),
      ) as List<dynamic>;
      expect(
        digests.map((file) => (file as Map<String, dynamic>)['path']),
        contains(r'data\app.so'),
      );
      // The launcher is already running when a call prevents the final
      // approval. Cancellation must still acquire the lock and remove stage.
      final waiting = powerShell(cancel, []);
      final cancelLog = File(path('cancel\\apply.log'));
      final approvalDeadline = DateTime.now().add(const Duration(seconds: 10));
      while (!(await readApplyLog(cancelLog))
              .contains('WAITING for application approval') &&
          DateTime.now().isBefore(approvalDeadline)) {
        await Future<void>.delayed(const Duration(milliseconds: 80));
      }
      expect(
        await readApplyLog(cancelLog),
        contains('WAITING for application approval'),
      );
      final cancellation = await runCheck(cancel, ['-DiscardStage'], 0);
      expect((await waiting).exitCode, 3);
      expect(
        await readApplyLog(cancelLog),
        contains('did not authorize activation'),
      );
      expect(await permit(cancel).exists(), isFalse);
      expect(
        Directory(path('$install.grchat-stage-cancel')).existsSync(),
        isFalse,
        reason: 'cancel left a stage behind\n$cancellation',
      );
      expect(previous.existsSync(), isTrue);

      final tampered = await updater('tampered');
      await runCheck(tampered, ['-StageOnly'], 0);
      // The simulated parent has already exited, but never gave permission.
      expect((await powerShell(tampered, [])).exitCode, 3);
      expect(previous.existsSync(), isTrue);
      expect(File(path('tampered\\update.zip')).existsSync(), isTrue);
      expect(
        Directory(path('$install.grchat-backup-tampered')).existsSync(),
        isFalse,
      );
      await File(path('$install.grchat-stage-tampered\\data\\app.so'))
          .writeAsString('changed');
      expect((await authorize(tampered)).exitCode, 1);
      expect(previous.existsSync(), isTrue);

      final interrupted = await updater('interrupted');
      await runCheck(interrupted, ['-StageOnly'], 0);
      // Reproduce the observable state between directory moves after a process
      // stop. Recovery uses only the saved backup and the known identity.
      await Directory(path(install))
          .rename(path('$install.grchat-backup-interrupted'));
      expect(
        previous.existsSync(),
        isFalse,
        reason: 'install was moved to backup',
      );
      await runCheck(interrupted, ['-Recover'], 0);
      expect(previous.existsSync(), isTrue);
      await runCheck(interrupted, ['-Recover'], 0);

      final valid = await updater('valid');
      expect(
        (await powerShell(valid, ['-StageOnly'])).exitCode,
        0,
        reason: File(path('valid\\apply.log')).readAsStringSync(),
      );
      expect(
        (await powerShell(valid, ['-StageOnly'])).exitCode,
        1,
        reason: 'same attempt may not overwrite the validated stage',
      );
      expect(previous.existsSync(), isTrue);
      final blockedBackup = await Directory(
        path('$install.grchat-backup-valid'),
      ).create();
      final blocked = await authorize(valid);
      expect(
        blocked.exitCode,
        1,
        reason: 'activation cannot overwrite a backup',
      );
      expect(previous.existsSync(), isTrue);
      expect(
        File(path('$install.grchat-stage-valid\\$exe')).existsSync(),
        isTrue,
      );
      await blockedBackup.delete();
      // Even a failed authorized attempt must not be replayable by the launcher.
      expect((await powerShell(valid, [])).exitCode, 3);
      expect(previous.existsSync(), isTrue);

      final launched = await authorize(valid);
      expect(launched.exitCode, 1);
      expect(previous.existsSync(), isTrue);
      expect(
        File(path('$install.grchat-failed-valid\\$exe')).existsSync(),
        isTrue,
      );
      expect(
        File(path('valid\\apply.log')).readAsStringSync(),
        contains('ROLLBACK restored previous directory'),
      );

      final headless = await updater('headless');
      await runCheck(headless, ['-StageOnly'], 0);
      await runCheck(headless, [], 1);
      expect(previous.existsSync(), isTrue);
      expect(
        File(path('headless\\apply.log')).readAsStringSync(),
        contains('ROLLBACK restored previous directory'),
      );

      final profileMarker = await File(path('profile.marker'))
          .writeAsString('synthetic profile');
      final beta = await updater('beta');
      await runCheck(beta, ['-StageOnly'], 0);
      final busy = await File(path('fixture.busy'))
          .writeAsString('active call');
      await runCheck(beta, [], 0);
      expect(
        File(path('$install.grchat-backup-beta\\old.marker')).existsSync(),
        isTrue,
      );
      expect(
        File(path('beta\\apply.log')).readAsStringSync(),
        contains('OK retained previous version'),
      );
      final stable = await updater(
        'stable',
        version: '2.0.0+3',
        installed: '2.0.0-beta.2+2',
      );
      await runCheck(stable, ['-StageOnly'], 0);
      try {
        final held = await runCheck(stable, [], 1);
        expect(
          held,
          contains('Another instance is still using the installation'),
        );
        expect(File(path('unexpected-close')).existsSync(), isFalse);
        expect(
          Directory(path('$install.grchat-backup-stable')).existsSync(),
          isFalse,
        );
        expect(
          File(path('$install.grchat-stage-stable\\$exe')).existsSync(),
          isTrue,
        );
      } finally {
        await busy.delete();
      }
      await runCheck(stable, [], 0);
      expect(File(path('unexpected-close')).existsSync(), isFalse);
      expect(
        File(path('stable\\apply.log')).readAsStringSync(),
        contains('OK retained previous version'),
      );
      expect(await profileMarker.readAsString(), 'synthetic profile');

      final launcherDir = await Directory(path('Путь со скриптом')).create();
      final launcher = File.fromUri(launcherDir.uri.resolve('start test.ps1'));
      final launchedMarker = File.fromUri(
        launcherDir.uri.resolve('launched.txt'),
      );
      await launcher.writeAsString(
        r"[IO.File]::WriteAllText((Join-Path $PSScriptRoot 'launched.txt'), 'started')",
      );
      final cmd = await Process.start(
        'cmd.exe',
        UpdateCenter.updaterArgv(launcher.path),
        workingDirectory: launcherDir.path,
      );
      expect(await cmd.exitCode.timeout(const Duration(seconds: 10)), 0);
      final deadline = DateTime.now().add(const Duration(seconds: 10));
      while (!await launchedMarker.exists() &&
          DateTime.now().isBefore(deadline)) {
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
      expect(await launchedMarker.readAsString(), 'started');
    },
    skip: !Platform.isWindows,
    timeout: const Timeout(Duration(minutes: 3)),
  );
}
