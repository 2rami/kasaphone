import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:web_socket_channel/web_socket_channel.dart';

import '../agent/llm.dart';
import '../config.dart';
import 'resample.dart';

/// 음성 서버 의 kasavoice 관문 — 귀(받아쓰기·끼어들기 판정)와 입(나쵸 목소리).
/// 맥의 파이썬 다리(kasavoice _bridge)가 하던 일을 앱이 맡는다: 소리를 /audio 웹소켓으로 흘리고, 관문이 묻는 판정을 대신 답한다.
class VoiceGateway {
  static final _base = Uri.parse('http://127.0.0.1:${Config.gatewayPort}');
  static const ttsRate = 44100, earRate = 16000;

  Process? _tunnel;
  WebSocketChannel? _ws;
  final _tts = StreamController<Int16List>.broadcast();
  final _flush = StreamController<void>.broadcast();
  final _updates = StreamController<Map<String, dynamic>>.broadcast();

  /// 나쵸 목소리(44.1kHz) 조각
  Stream<Int16List> get tts => _tts.stream;

  /// 지난 hear 로 받은 말의 끝에서 받아쓰기가 나오기까지(관문이 잰 것, ms)
  int? lastLagMs;

  /// 지난 say 를 보낸 뒤 나쵸 목소리 첫 조각이 이 앱에 닿기까지(ms)
  int? firstAudioMs;
  Stopwatch? _sayClock;

  /// 지난 say 가 끊겼을 때 상대에게 들렸을 데까지와 못 한 말(관문 어림). 안 끊겼으면 null
  String? lastSaid, lastUnsaid;

  /// 상대가 말을 끊었다 — 아직 안 나간 목소리를 버린다
  Stream<void> get flushes => _flush.stream;

  /// 귀가 앞 말을 고쳐 들었을 때 관문이 바로 밀어 주는 보강(hear 를 기다리지 않는다)
  Stream<Map<String, dynamic>> get updates => _updates.stream;

  Future<Map<String, dynamic>?> status() async {
    try {
      final r = await http.get(_base.resolve('/status')).timeout(const Duration(seconds: 3));
      return jsonDecode(r.body) as Map<String, dynamic>;
    } catch (_) {
      return null;
    }
  }

  Future<ProcessResult> _ssh(String cmd) =>
      Process.run('ssh', ['-o', 'BatchMode=yes', '-o', 'ConnectTimeout=8', Config.voiceHost, cmd]);

  /// 터널·관문·나쵸 목소리 서버를 차례로 띄운다. 음성 서버 는 사무실 랜이라 밖에서는 넷버드가 켜져 있어야 닿는다.
  Future<String?> ensureUp(void Function(String) progress) async {
    var st = await status();
    if (st == null) {
      progress('음성 서버 로 터널을 연다');
      _tunnel ??= await Process.start('ssh', [
        '-N', '-o', 'ExitOnForwardFailure=yes', '-o', 'ServerAliveInterval=30',
        '-L', '${Config.gatewayPort}:127.0.0.1:${Config.gatewayPort}', Config.voiceHost,
      ]);
      for (var i = 0; i < 10 && st == null; i++) {
        await Future.delayed(const Duration(milliseconds: 500));
        st = await status();
      }
    }
    if (st == null) {
      progress('관문을 켠다');
      final r = await _ssh('~/kasavoice/run.sh start');
      if (r.exitCode == 255) return '음성 서버 에 못 닿는다 — 넷버드가 켜져 있는지 본다';
      for (var i = 0; i < 40 && st == null; i++) {
        await Future.delayed(const Duration(milliseconds: 500));
        st = await status();
      }
      if (st == null) return '관문이 안 뜬다 — 음성 서버 ~/kasavoice/gateway.log';
    }
    if (st['tts'] != true) {
      progress('나쵸 목소리 서버를 켠다(약 4분)');
      await _ssh('cd ~/nachovoice/ft/serve && (setsid nohup ./nacho_tts.sh >> watch.log 2>&1 < /dev/null &)');
      for (var i = 0; i < 100 && st?['tts'] != true; i++) {
        await Future.delayed(const Duration(seconds: 5));
        st = await status();
      }
      if (st?['tts'] != true) return '나쵸 목소리 서버가 안 떴다 — 음성 서버 ~/nachovoice/ft/serve/watch.log';
    }
    if ((st?['ear'] as Map?)?['ok'] != true) return '귀(통합 귀 :18006)가 안 붙었다';
    return null;
  }

  /// [hotwords]: 이 통화에 나올 이름 — 관문이 귀에 받아쓰기 힌트로 넘긴다
  void connectAudio({List<String> hotwords = const []}) {
    _ws?.sink.close();
    final q = hotwords.isEmpty ? '' : '?hotwords=${Uri.encodeQueryComponent(hotwords.join(','))}';
    final ws = WebSocketChannel.connect(Uri.parse('ws://127.0.0.1:${Config.gatewayPort}/audio$q'));
    _ws = ws;
    ws.stream.listen((m) {
      if (m is List<int>) {
        if (_sayClock != null && firstAudioMs == null) firstAudioMs = _sayClock!.elapsedMilliseconds;
        _tts.add(pcmFromBytes(m));
      } else if (m is String) {
        final j = jsonDecode(m) as Map<String, dynamic>;
        if (j['cmd'] == 'flush') _flush.add(null);
        if (j['cmd'] == 'judge') _judge(ws, j);
        if (j['cmd'] == 'update') _updates.add(j);
      }
    }, onError: (_) {}, onDone: () {
      if (_ws == ws) _ws = null;
    });
  }

  bool get audioUp => _ws != null;

  /// 상대 목소리(16kHz)
  void sendEar(Int16List pcm16k) => _ws?.sink.add(pcmToBytes(pcm16k));

  /// 겹친 말 판정에 덧붙일 맥락(통화 중이면 통화 용건·최근 대화). 있으면 「옆 사람과 하는 말」도 보기에 넣는다
  String Function()? judgeContext;

  static const _overlap = {
    'reply': '나쵸에게 하는 질문·반박·정정·새 요청이거나 멈추라는 말이다 — 하던 말을 멈추고 이 말에 대답해야 한다',
    'continue': '나쵸 말에 붙인 맞장구·감탄·짧은 혼잣말이다 — 하던 말을 끝까지 이어 가면 된다',
    'aside': '옆 사람과 주고받는 말·웃음·통화 밖 소리다 — 나쵸에게 하는 말이 아니니 이어 가면 된다',
  };

  /// 나쵸가 말하는 중에 상대가 말을 얹었을 때 계속할지 멈출지 — 관문은 Jev 판정을 다리(이 앱)에 맡긴다
  Future<void> _judge(WebSocketChannel ws, Map<String, dynamic> m) async {
    final ctx = judgeContext?.call();
    final d = await Llm.decide(
      ctx == null ? m['state'] as String : '${m['state']}\n\n$ctx',
      m['instructions'] as String,
      ctx == null ? (m['criteria'] as Map).cast<String, String>() : _overlap,
      limit: const Duration(seconds: 3),
    );
    // 답이 없으면 관문이 글 길이로 스스로 정한다
    if (d == null) return;
    // 관문은 reply 만 끊는다 — 옆 사람과 하는 말은 맞장구처럼 흘려보낸다
    ws.sink.add(jsonEncode({'cmd': 'judged', 'id': m['id'], 'choice': d.$1 == 'aside' ? 'continue' : d.$1, 'p': d.$2}));
  }

  /// 귀에 쌓인 것을 비운다(걸기 전 잡음 등)
  Future<void> drain() async => hear(0.1);

  /// 상대 말을 기다린다. 말 한 덩이(turn·interrupt)만 글로 돌려준다
  Future<List<String>> hear(double waitSec) async {
    final (items, _) = await hearAll(waitSec, partial: false);
    return [
      for (final it in items)
        if (isSpeech(it) && (it['text'] as String).trim().isNotEmpty) it['text'] as String
    ];
  }

  static bool isSpeech(Map<String, dynamic> it) => it['kind'] == 'turn' || it['kind'] == 'interrupt';

  /// 지난 hear 뒤로 통합 귀가 낸 것 전부 — 말(turn·끊고 들어온 interrupt), 나쵸가 말하는 중의 맞장구(backchannel),
  /// 웃음 같은 소리(sound), 말하는 도중 받아쓰기(partial), 앞서 준 말에 뒤늦게 붙은 보강(updates: 옴니가 고쳐 쓴 글 fixed·
  /// 둘째 귀 second·화자 speaker·기분 mood/p·말투 tone). 말이 아닌 것만 와도 일찍 돌아온다
  Future<(List<Map<String, dynamic>>, List<Map<String, dynamic>>)> hearAll(double waitSec, {bool partial = true}) async {
    final r = await http
        .get(_base.resolve('/hear?wait=$waitSec&rich=0${partial ? '&partial=1' : ''}'))
        .timeout(Duration(milliseconds: (waitSec * 1000).round() + 15000));
    final j = jsonDecode(r.body) as Map;
    final items = [for (final it in j['items'] as List) (it as Map).cast<String, dynamic>()];
    final updates = [for (final it in (j['updates'] as List? ?? const [])) (it as Map).cast<String, dynamic>()];
    final lags = [
      for (final it in items)
        if (isSpeech(it) && it['lag_ms'] is int) it['lag_ms'] as int
    ];
    if (lags.isNotEmpty) lastLagMs = lags.reduce((a, b) => a > b ? a : b);
    return (items, updates);
  }

  /// 나쵸 목소리로 말한다. 다 말하면 null, 상대가 끊고 들어오면 그 말을 돌려준다
  Future<String?> say(String text) async {
    firstAudioMs = null;
    lastSaid = lastUnsaid = null;
    _sayClock = Stopwatch()..start();
    final r = await http
        .post(_base.resolve('/say'),
            headers: {'Content-Type': 'application/json'}, body: jsonEncode({'text': text, 'clips': Config.clipSet}))
        .timeout(const Duration(minutes: 3));
    final j = jsonDecode(r.body) as Map;
    lastSaid = j['said'] as String?;
    lastUnsaid = j['unsaid'] as String?;
    if (j['status'] == 'cut') return (j['heard'] as String?) ?? '';
    if (j['status'] == 'error') throw StateError('말하기 실패');
    return null;
  }

  Future<void> stopSpeaking() async {
    try {
      await http.post(_base.resolve('/stop'));
    } catch (_) {}
  }

  void close() {
    _ws?.sink.close();
    _ws = null;
    _tunnel?.kill();
    _tunnel = null;
  }
}
