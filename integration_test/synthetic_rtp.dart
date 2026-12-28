import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:grchat_client/src/transport/client_request_id.dart';

/// Synthetic Chromium answerer for the opt-in Windows integration test only.
/// No getUserMedia, screen capture, STUN, user profile or media recording.
class SyntheticRtp {
  HttpServer? _server;
  Process? _process;
  final _reply = Completer<String>();
  final _path = '/R32-${newClientRequestId()}';

  Future<String> answer(String offer) async {
    final server = _server = await HttpServer.bind(
      InternetAddress.loopbackIPv4,
      0,
    );
    final origin = 'http://127.0.0.1:${server.port}';
    server.listen((request) async {
      final response = request.response;
      response.headers.set('Cache-Control', 'no-store');
      if (request.uri.path != _path || request.requestedUri.origin != origin) {
        response.statusCode = HttpStatus.notFound;
      } else if (request.method == 'GET') {
        response.headers.contentType = ContentType.html;
        response.write(_html.replaceFirst('OFFER_JSON', jsonEncode(offer)));
      } else if (request.method == 'POST' &&
          request.headers.value('Origin') == origin &&
          request.contentLength > 0 &&
          request.contentLength <= 24000 &&
          !_reply.isCompleted) {
        final body = await utf8.decoder.bind(request).join();
        if (!_reply.isCompleted) _reply.complete(body);
      } else {
        response.statusCode = HttpStatus.badRequest;
      }
      await response.close();
    });
    final profile = await Directory.systemTemp.createTemp('r32-synthetic-');
    _process = await Process.start(
      r'C:\Program Files (x86)\Microsoft\Edge\Application\msedge.exe',
      [
        '--headless=new',
        '--user-data-dir=${profile.path}',
        '--no-first-run',
        '--disable-background-networking',
        '--disable-sync',
        '--disable-extensions',
        '--autoplay-policy=no-user-gesture-required',
        '--mute-audio',
        '--disable-background-timer-throttling',
        '--disable-renderer-backgrounding',
        '$origin$_path',
      ],
    );
    unawaited(_process!.stdout.drain<void>());
    unawaited(_process!.stderr.drain<void>());
    return _reply.future.timeout(const Duration(seconds: 25));
  }

  Future<void> check(RTCPeerConnection pc) async {
    int samples = 0, frames = 0, videoBytes = 0, audioBytes = 0;
    for (var i = 0; i < 24; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 500));
      for (final report in await pc.getStats()) {
        if (report.type != 'inbound-rtp') continue;
        final row = report.values;
        int n(String key) => int.tryParse('${row[key]}') ?? 0;
        if ((row['kind'] ?? row['mediaType']) == 'video') {
          frames = n('framesDecoded');
          videoBytes = n('bytesReceived');
        } else if ((row['kind'] ?? row['mediaType']) == 'audio') {
          samples = n('totalSamplesReceived');
          audioBytes = n('bytesReceived');
        }
      }
      if (frames >= 30 && samples >= 24000) break;
    }
    // Only public counters. Never print the SDP, identifiers or ICE addresses.
    // ignore: avoid_print
    print(
      'Synthetic RTP framesDecoded=$frames samples=$samples videoBytes=$videoBytes audioBytes=$audioBytes',
    );
    expect(frames, greaterThan(0));
    expect(samples, greaterThan(0));
    expect(videoBytes, greaterThan(0));
    expect(audioBytes, greaterThan(0));
  }

  Future<void> close() async {
    await _server?.close(force: true);
    _process?.kill();
  }

  static const _html = r'''<!doctype html><meta charset="utf-8">
  <canvas width="320" height="180"></canvas><script>
  (async () => {
    const p = window.pc = new RTCPeerConnection({iceServers: []});
    const c = document.querySelector("canvas"), g = c.getContext("2d");
    let i = 0;
    setInterval(() => {
      g.fillStyle="#082040"; g.fillRect(0,0,320,180);
      g.fillStyle="#ace03f"; g.fillRect((++i*3)%300,0,20,180);
    }, 66);
    const a=window.audio = new AudioContext(), src=a.createOscillator(), gain=a.createGain();
    gain.gain.value=0.001;
    const dest=a.createMediaStreamDestination();
    src.connect(gain); gain.connect(dest); src.start(); await a.resume();
    await p.setRemoteDescription({type:"offer",sdp:OFFER_JSON});
    for(const s of [dest.stream,c.captureStream(15)]) p.addTrack(s.getTracks()[0],s);
    const gathered = new Promise(resolve => p.onicecandidate = e => { if(!e.candidate) resolve(); });
    await p.setLocalDescription(await p.createAnswer());
    await gathered;
    await fetch(location.pathname, {method:"POST",body:p.localDescription.sdp});
  })().catch(() => fetch(location.pathname,{method:"POST",body:"generation failed"}));
  </script>''';
}
