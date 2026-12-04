import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'agent/call_session.dart';
import 'app_state.dart';
import 'config.dart';

/// 에이전트가 kasaphone CLI 로 통화를 잡는 창구(이 맥 안에서만). 대답은 앱 안의 빠른 모델이 바로 짓고, 에이전트는
/// 통화 줄을 지켜보다 지시를 일러 주거나 직접 끼어든다 — 에이전트가 차례마다 생각하면 대답이 3초 넘게 늦었다.
class ControlServer {
  final AppState app;
  HttpServer? _server;
  CallSession? _handed; // /incoming 이 이미 알려 준 받은 전화

  ControlServer(this.app);

  Future<void> start() async {
    try {
      _server = await HttpServer.bind(InternetAddress.loopbackIPv4, Config.controlPort);
    } on SocketException {
      return; // 앱이 이미 하나 떠 있다
    }
    _server!.listen(_handle);
  }

  void close() => _server?.close(force: true);

  Future<void> _handle(HttpRequest req) async {
    var code = 200;
    Object out;
    try {
      final raw = req.method == 'POST' ? await utf8.decoder.bind(req).join() : '';
      final body = raw.isEmpty ? <String, dynamic>{} : jsonDecode(raw) as Map<String, dynamic>;
      out = await _route(req.method, req.uri, body);
    } on _Refuse catch (e) {
      code = 409;
      out = {'error': e.why};
    } catch (e) {
      code = 500;
      out = {'error': '$e'};
    }
    req.response
      ..statusCode = code
      ..headers.contentType = ContentType.json
      ..write(jsonEncode(out));
    await req.response.close();
  }

  CallSession _live() {
    final s = app.call;
    if (s == null || !app.busy) throw _Refuse('통화 중이 아니다');
    return s;
  }

  Future<Object> _route(String method, Uri uri, Map<String, dynamic> body) async {
    switch ('$method ${uri.path}') {
      case 'GET /status':
        final s = app.call;
        return {
          'kit': app.kit != null,
          'phone': app.status.label.$1,
          'busy': app.busy,
          'answering': app.answering,
          'via': app.status.port,
          if (s != null) ...{'phase': s.phase.name, 'number': s.number, 'incoming': s.incoming},
        };

      case 'POST /dial':
        if (app.kit == null) throw _Refuse('키트가 안 꽂혀 있다');
        if (app.busy) throw _Refuse('이미 통화 중이다');
        final minutes = (body['max_min'] as num?)?.toDouble() ?? 15;
        unawaited(app.startCall(body['number'] as String, (body['brief'] as String?) ?? '',
            maxLength: Duration(seconds: (minutes * 60).round()), ownerLine: body['owner'] == true));
        final s = app.call!;
        // 엔진 터널 열기와 신호 1분을 기다린다
        final until = DateTime.now().add(const Duration(seconds: 100));
        while (s.phase != CallPhase.talking && s.phase != CallPhase.ended && DateTime.now().isBefore(until)) {
          await Future.delayed(const Duration(milliseconds: 200));
        }
        final why = s.transcript.where((l) => l.who == Who.system).map((l) => l.text).lastOrNull;
        return {'phase': s.phase.name, 'log': s.logPath, 'last': why};

      case 'POST /answering':
        app.answering = body['on'] == true;
        app.answerBrief = ((body['brief'] as String?) ?? '').trim();
        // 받을 때 엔진 터널을 열면 울리는 동안 늦는다 — 지금 열어 둔다. 옛 목소리 관문은 켜지 않는다(관문이 켜는 나쵸
        // 목소리 서버 46GB 가 같은 음성 서버 의 전이중 엔진을 밀어낸다)
        final err = app.answering ? await app.duplexVoice.ensureUp((_) {}) : null;
        return {'answering': app.answering, 'engine': err ?? 'ok'};

      case 'GET /incoming':
        // 받은 전화가 이어지면(또는 받기 전에 끊기면) 돌아온다. 같은 통화는 한 번만 알린다
        final wait = double.tryParse(uri.queryParameters['wait'] ?? '') ?? 50;
        final until = DateTime.now().add(Duration(milliseconds: (wait * 1000).round()));
        app.agentsWaiting++;
        try {
          while (DateTime.now().isBefore(until)) {
            final s = app.call;
            if (s != null && s.incoming && s != _handed &&
                (s.phase == CallPhase.talking || s.phase == CallPhase.ended)) {
              _handed = s;
              return {'phase': s.phase.name, 'number': s.number, 'name': app.nameOf(s.number), 'log': s.logPath};
            }
            await Future.delayed(const Duration(milliseconds: 200));
          }
        } finally {
          app.agentsWaiting--;
        }
        return {'phase': null};

      case 'GET /hear':
        // 끝난 통화도 남은 줄은 다 넘긴다
        final s = app.call;
        if (s == null) throw _Refuse('통화가 없었다');
        final wait = double.tryParse(uri.queryParameters['wait'] ?? '') ?? 15;
        final lines = await s.follow(Duration(milliseconds: (wait * 1000).round()));
        return {
          'ended': lines == null,
          'lines': [
            for (final l in lines ?? const <CallLine>[])
              {
                'at': l.at.toIso8601String().substring(11, 21),
                'who': l.who.name,
                'text': l.text,
                if (l.tag != null) 'tag': l.tag,
                if (l.about.isNotEmpty) 'about': l.about,
              },
          ],
        };

      case 'POST /hint':
        final text = ((body['text'] as String?) ?? '').trim();
        if (text.isEmpty) throw _Refuse('지시가 비었다');
        _live().hint(text, now: body['now'] == true);
        return {'status': 'done'};

      case 'POST /say':
        final s = _live();
        final text = ((body['text'] as String?) ?? '').trim();
        if (text.isEmpty) throw _Refuse('할 말이 비었다');
        try {
          final cut = await s.speak(text);
          return {
            'status': cut == null ? 'done' : 'cut',
            'heard': cut,
            'first_audio_ms': app.voice.firstAudioMs,
            if (cut != null) 'said': app.voice.lastSaid,
            if (cut != null) 'unsaid': app.voice.lastUnsaid,
          };
        } on StateError catch (e) {
          throw _Refuse(e.message);
        }

      case 'POST /keys':
        final digits = (body['digits'] as String?) ?? '';
        if (!RegExp(r'^[0-9*#]+$').hasMatch(digits)) throw _Refuse('누를 번호는 0-9·*·# 만: $digits');
        _live().keys(digits);
        return {'status': 'done'};

      case 'POST /hangup':
        // 통화 기록 없이 폰에 남은 통화(키트 줄이 끊겼다 다시 붙는 사이 끊기가 닿지 못한 것)도 지금 키트로 끊는다
        if (!app.busy && app.status.call && app.kit != null) {
          app.kit!.hangUp();
          return {'phase': 'ended', 'log': null};
        }
        final s = _live();
        s.end();
        final until = DateTime.now().add(const Duration(seconds: 10));
        while (s.phase != CallPhase.ending && s.phase != CallPhase.ended && DateTime.now().isBefore(until)) {
          await Future.delayed(const Duration(milliseconds: 100));
        }
        return {'phase': s.phase.name, 'log': s.logPath};
    }
    throw _Refuse('모르는 요청: $method ${uri.path}');
  }
}

class _Refuse implements Exception {
  final String why;
  _Refuse(this.why);
}
