// Opt-in Windows lab. Run through tool/r321/update-chain.ps1 only.
// Neither the release signing key nor the real update channel is used here.
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:grchat_client/src/update/update_service.dart';

void main() {
  test('Isolated installed package, two Ed25519-verified Demo upgrades', () async {
    const path = String.fromEnvironment('GRCHAT_CHAIN_ROOT');
    final root = Directory(path);
    File at(String name) => File.fromUri(root.uri.resolve(name));
    expect(Platform.isWindows && path.isNotEmpty, isTrue);
    expect(await at('disposable.marker').readAsString(), 'GRCHAT-DEMO');
    final legacy = at('legacy.zip');
    final verified = await UpdateCenter.verifyArchive(
      legacy,
      size: await legacy.length(),
      signature: UpdateCenter.parseHex(
        await at('legacy.sig').readAsString(),
        64,
      )!,
      publicKey: UpdateCenter.parseHex(UpdateCenter.updatePublicKeyHex, 32)!,
      sha256Sidecar: UpdateCenter.decodeSidecar(
        await at('legacy.sha256').readAsBytes(),
      ),
    );
    expect(
      verified,
      'cf1220104ace8414cd910a878d5ce35c42d303dbb0df3cefe05f175e461c2046',
    );
    final ed = Ed25519();
    final key = await ed.newKeyPair();
    final public = (await key.extractPublicKey()).bytes;
    final install = at('Тест GRChat').path;
    final log = at('verified.jsonl');
    await log.writeAsString('${jsonEncode({'legacy': verified})}\n');
    for (final (label, before, after) in [
      ('first', '1.5.7+1', '1.5.11+1'),
      ('interrupted', '1.5.11+1', '1.5.12+2'),
      ('second', '1.5.11+1', '1.5.12+2'),
    ]) {
      final zip = at('$label/update.zip');
      final bytes = await zip.readAsBytes();
      final digest = sha256.convert(bytes).toString();
      if (label == 'first') {
        expect(
          digest,
          'bd647af3d56466f0e9ead9f0766cf3d8d6079f6e33998cd6744004e2a44bd83d',
        );
      }
      final signature = (await ed.sign(bytes, keyPair: key)).bytes;
      final checked = await UpdateCenter.verifyArchive(
        zip,
        size: bytes.length,
        signature: signature,
        publicKey: public,
        sha256Sidecar: digest,
      );
      expect(checked, digest);
      final script = UpdateCenter.buildApplyScript(
        pid: 2147483647,
        zipPath: zip.path,
        dir: install,
        exe: '$install\\grchat_client.exe',
        log: at('$label/activation.log').path,
        version: after,
        installedVersion: before,
        archiveSha256: checked!,
      );
      // Never restart the legacy release on rollback. Test only the Demo
      // launch path. The detached installation remains available for review.
      final guarded = label == 'first'
          ? script.replaceAll(
              r'Start-Process -FilePath $entry -WorkingDirectory $install -ErrorAction Stop',
              "Write-UpdateLog 'LAB skipped legacy restart'",
            )
          : script;
      expect(guarded, contains(r'$started = Start-Process'));
      if (label == 'first') expect(guarded.split('LAB skipped').length, 3);
      final apply = at('$label/apply.ps1');
      await apply.writeAsString('\uFEFF$guarded');
      if (label == 'interrupted') {
        const moved = r'$moved = $true';
        expect(guarded.split(moved).length, 2);
        // Insert only a wait barrier. The launcher terminates this particular
        // process and uses the unaltered signed-package recovery script.
        await at('$label/pause.ps1').writeAsString(
          '\uFEFF${guarded.replaceFirst(moved, r"""
    $moved = $true
    [IO.File]::WriteAllText((Join-Path $PSScriptRoot 'paused'), 'ok')
    Start-Sleep -Seconds 90
""")}',
        );
      }
      await log.writeAsString(
        '${jsonEncode({'name': label, 'from': before, 'to': after, 'sha256': checked, 'testEd25519': true})}\n',
        mode: FileMode.append,
        flush: true,
      );
    }
  }, timeout: const Timeout(Duration(minutes: 4)));
}
