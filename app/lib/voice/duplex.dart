import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:web_socket_channel/web_socket_channel.dart';

import '../config.dart';
import 'resample.dart';

/// WAV 바이트에서 빠르기와 16비트 소리를 꺼낸다 — 「data」 덩이 앞에 다른 덩이가 붙기도 해서 찾아간다
(int, Int16List) wavPcm(Uint8List b) {
  var rate = 0, i = 12;
  while (i + 8 <= b.length) {
    final id = String.fromCharCodes(b.sublist(i, i + 4));
    final size = ByteData.sublistView(b, i + 4, i + 8).getUint32(0, Endian.little);
    if (id == 'fmt ') rate = ByteData.sublistView(b, i + 12, i + 16).getUint32(0, Endian.little);
    if (id == 'data') return (rate, pcmFromBytes(b.sublist(i + 8, (i + 8 + size).clamp(0, b.length))));
    i += 8 + size + (size & 1);
  }
  throw StateError('WAV 에 data 덩이가 없다');
}

/// 음성 서버 의 나쵸 전이중 엔진(nacho-duplex `duplex_rt.py --serve`) — 귀·생각·입이 한 통화 서버다. 통화 소리(16kHz)를 웹소켓으로
/// 흘리면 나쵸 목소리(24kHz)와 통화 사건(들은 말·한 말·도구·끼어들어 멈춤)이 돌아온다. 언제 말하고 멈출지도 엔진이 정한다.
class DuplexVoice {
  static const voiceRate = 24000, earRate = 16000;

  // 엔진은 받은 덩이마다 한 번 돈다 — 키트 틀(7.5ms)을 그대로 보내면 1초에 133번 깨운다. 통화 페이지처럼 40ms 로 묶는다
  static const _block = 640;

  // 엔진이 통화를 열었을 때 보내는 첫 알림(rt_server.py) — 그 밖의 알림은 못 연 까닭이다
  static const _ready = '말씀하세요';

  Process? _tunnel;
  WebSocketChannel? _ws;
  final _audio = StreamController<Int16List>.broadcast();
  final _events = StreamController<Map<String, dynamic>>.broadcast();
  final _held = <int>[];

  /// 나쵸 목소리([voiceRate]) 조각
  Stream<Int16List> get audio => _audio.stream;

  /// 통화 사건 — type: heard(받아쓴 어절)·said(나쵸가 한 문장)·ask(도구 부름)·result(도구 결과)·cut(상대가 끼어들어 멈춤)·
  /// end·idle(말 끝)·status
  Stream<Map<String, dynamic>> get events => _events.stream;

  /// 엔진과 통화가 이어져 있나 — 엔진은 맥락이 차면(한 통화 2분 40초쯤) 스스로 닫는다
  bool get up => _ws != null;

  Uri _url(String path, [String scheme = 'http']) =>
      Uri.parse('$scheme://127.0.0.1:${Config.duplexPort}/t/${Config.duplexToken}/$path');

  Future<bool> _alive() async {
    try {
      return (await http.get(_url('')).timeout(const Duration(seconds: 3))).statusCode == 200;
    } catch (_) {
      return false;
    }
  }

  /// 터널을 열고 엔진이 떠 있는지 본다. 엔진은 여기서 켜지 않는다 — 무게를 올리는 데 9분이고 음성 서버 메모리 44GB 를 쓴다
  Future<String?> ensureUp(void Function(String) progress) async {
    if (Config.duplexToken == null) return '전이중 엔진 열쇠가 없다 — ~/.config/nacho-duplex.token';
    if (await _alive()) return null;
    progress('음성 서버 전이중 엔진으로 터널을 연다');
    _tunnel?.kill();
    _tunnel = await Process.start('ssh', [
      '-N', '-o', 'BatchMode=yes', '-o', 'ExitOnForwardFailure=yes', '-o', 'ServerAliveInterval=15',
      '-L', '127.0.0.1:${Config.duplexPort}:127.0.0.1:${Config.duplexRemotePort}', Config.voiceHost,
    ]);
    for (var i = 0; i < 16; i++) {
      await Future.delayed(const Duration(milliseconds: 500));
      if (await _alive()) return null;
    }
    return '전이중 엔진에 못 닿는다 — 음성 서버 ~/duplex-test/run-live.sh 가 떠 있는지, 넷버드가 켜져 있는지 본다';
  }

  /// 이 통화의 시스템 프롬프트를 엔진 옆에 둔다 — 엔진은 통화를 열 때마다 `rt/profiles/이름.txt` 를 읽는다
  Future<String?> putProfile(String name, String text) async {
    try {
      final p = await Process.start('ssh', [
        '-o', 'BatchMode=yes', '-o', 'ConnectTimeout=8', Config.voiceHost, 'cat > ~/duplex-test/rt/profiles/$name.txt',
      ]);
      p.stdin.add(utf8.encode('$text\n'));
      await p.stdin.close();
      final code = await p.exitCode.timeout(const Duration(seconds: 15));
      return code == 0 ? null : '통화 프로필을 엔진에 못 올렸다(ssh $code)';
    } catch (e) {
      return '통화 프로필을 엔진에 못 올렸다($e)';
    }
  }

  /// 통화를 연다. 열렸으면 null, 못 열었으면 엔진이 알린 까닭(다른 통화가 이어지고 있다 등)
  Future<String?> connect(String profile) {
    hangUp();
    final ws = WebSocketChannel.connect(_url('ws?gain=0&ear=rich&profile=$profile', 'ws'));
    _ws = ws;
    final opened = Completer<String?>();
    ws.stream.listen((m) {
      if (m is List<int>) {
        _audio.add(pcmFromBytes(m));
        return;
      }
      final j = jsonDecode(m as String) as Map<String, dynamic>;
      if (j['type'] == 'status' && !opened.isCompleted) {
        opened.complete(j['text'] == _ready ? null : '전이중 엔진: ${j['text']}');
        return;
      }
      _events.add(j);
    }, onError: (_) {}, onDone: () {
      if (_ws == ws) _ws = null;
      if (!opened.isCompleted) opened.complete('전이중 엔진이 통화를 열지 않고 닫았다');
    });
    return opened.future.timeout(const Duration(seconds: 20), onTimeout: () {
      hangUp();
      return '전이중 엔진이 통화를 열지 않는다';
    });
  }

  /// 상대 목소리([earRate])
  void sendEar(Int16List pcm16k) {
    final ws = _ws;
    if (ws == null) return;
    _held.addAll(pcm16k);
    while (_held.length >= _block) {
      ws.sink.add(pcmToBytes(Int16List.fromList(_held.sublist(0, _block))));
      _held.removeRange(0, _block);
    }
  }

  static String _key(String text) {
    // FNV-1a — 글마다 파일 하나를 가르기만 하면 된다
    final bytes = utf8.encode(text);
    var h = 0x811c9dc5;
    for (final b in bytes) {
      h = ((h ^ b) * 0x01000193) & 0xffffffff;
    }
    return '${h.toRadixString(16)}-${bytes.length}';
  }

  /// 엔진의 말 패스로 글을 읽힌다([voiceRate]). 같은 글은 한 번만 만들어 둔다 — 녹음 안내처럼 통화마다 같은 말은 받자마자
  /// 나가야 하는데, 새로 만들면 몇 초 걸린다. 엔진이 통화에서 말하는 중이면 못 만든다(null)
  Future<Int16List?> clip(String text) async {
    final dir = Directory('${Config.dataDir.path}${Platform.pathSeparator}duplex-clips')..createSync(recursive: true);
    final f = File('${dir.path}${Platform.pathSeparator}${_key(text)}.pcm');
    if (f.existsSync()) return pcmFromBytes(f.readAsBytesSync());
    try {
      // 409 는 엔진의 말 패스가 바쁘다는 뜻이다 — 나쵸가 한 마디 하는 중이거나, 방금 끝난 통화를 엔진이 아직 닫는 중(녹음 쓰기 몇 초)
      for (var i = 0; i < 6; i++) {
        final r = await http.post(_url('tts'), body: utf8.encode(text)).timeout(const Duration(minutes: 1));
        if (r.statusCode == 409) {
          await Future.delayed(const Duration(milliseconds: 1500));
          continue;
        }
        if (r.statusCode != 200) return null;
        final (rate, pcm) = wavPcm(r.bodyBytes);
        final out = rate == voiceRate ? pcm : Resampler(rate, voiceRate).process(pcm);
        f.writeAsBytesSync(pcmToBytes(out));
        return out;
      }
      return null;
    } catch (_) {
      return null;
    }
  }

  /// 엔진과의 통화만 닫는다(터널은 둔다)
  void hangUp() {
    final ws = _ws;
    _ws = null;
    _held.clear();
    ws?.sink.close();
  }

  void close() {
    hangUp();
    _tunnel?.kill();
    _tunnel = null;
  }
}
