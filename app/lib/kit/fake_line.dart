import 'dart:async';
import 'dart:collection';
import 'dart:math';
import 'dart:typed_data';

import '../voice/msbc.dart';
import '../voice/resample.dart';
import 'line.dart';
import 'link.dart';

/// 키트 없이 통화 전체를 돌려 보는 가짜 회선. 받으면 상대 대사를 차례로 흘리고, 우리 목소리가 1초 넘게
/// 끊기면 다음 대사를 한다. 폰처럼 7.5ms 마다 소리 틀을 내고(광대역이면 mSBC 로 지었다 푼 소리),
/// 우리 목소리는 키트처럼 1초 완충에 받아 같은 시계로 빼 가며 바닥난(끊김)·넘친 횟수를 센다.
class FakeLine implements PhoneLine {
  final List<Int16List> lines; // 상대 대사들([lineRate])
  final int lineRate;
  final Duration answerAfter;
  @override
  final int rate;
  late final List<Int16List> _said = rate == lineRate ? lines : [for (final l in lines) Resampler(lineRate, rate).process(l)];
  late final int _n = rate * 3 ~/ 400; // 7.5ms 틀
  final _wbEnc = MsbcEncoder(), _wbDec = MsbcDecoder();

  /// 우리가 보내는 동안 상대 소리 틀이 사라지는 몫. 키트의 USB 칩(CH552)은 컴퓨터가 보내는 동안 반대쪽을
  /// 이만큼 흘린다(양쪽 8kB/s 에서 5~6% 실측)
  final double lossWhileSending;
  final _rng = Random(7);
  final _conceal = Concealer(); // 진짜 키트 틀처럼 순번을 매겨 흘리고 앱(Kit)과 같은 메우기를 거친다
  int _seq = 0;

  FakeLine(this.lines,
      {this.answerAfter = const Duration(seconds: 2), this.lossWhileSending = 0, this.rate = 8000, this.lineRate = 8000});

  final _events = StreamController<KitEvent>.broadcast();
  final _audio = StreamController<Int16List>.broadcast();
  final received = <int>[]; // 우리가 보낸 목소리 전부 — 시험에서 실제로 소리가 나갔는지 본다
  Timer? _clock;
  int _next = 0;
  Int16List? _speaking;
  int _at = 0;
  DateTime _lastOurs = DateTime.now();
  bool _heardUs = false;
  final _kitBuf = ListQueue<int>();
  late final int _kitCap = rate; // 펌웨어 MIC_BYTES 와 같은 1초
  int gaps = 0, drops = 0;
  bool _played = false;
  int? _dryAt;
  // 타이머는 늦게 깨기도 하니 흐른 시간만큼 틀을 낸다 — 폰 소리 시계처럼 실제 시간과 같은 빠르기
  final _since = Stopwatch();
  int _frames = 0;

  @override
  Stream<KitEvent> get events => _events.stream;
  @override
  Stream<Int16List> get audio => _audio.stream;

  void _emit(String line) => _events.add(KitEvent.parse(line));

  @override
  void dial(String number) {
    _emit('at 0 0');
    _emit('setup 2');
    Timer(answerAfter, () {
      _emit('setup 3');
      _connect();
    });
  }

  void _connect() {
    _emit(rate == 16000 ? 'audio 3 60' : 'audio 2 60');
    _emit('setup 0');
    _emit('call 1');
    _say();
    _since.start();
    _clock = Timer.periodic(const Duration(microseconds: 7500), (_) {
      while (_frames * 7500 < _since.elapsedMicroseconds) {
        _frames++;
        _tick();
      }
    });
  }

  void _say() {
    if (_next < _said.length) {
      _speaking = _said[_next++];
      _at = 0;
    }
  }

  void _tick() {
    var frame = Int16List(_n);
    final s = _speaking;
    if (s != null) {
      final n = (s.length - _at).clamp(0, _n);
      frame.setRange(0, n, s, _at);
      _at += n;
      if (_at >= s.length) {
        _speaking = null;
        _heardUs = false;
      }
    } else if (_heardUs && DateTime.now().difference(_lastOurs) > const Duration(seconds: 1)) {
      if (_next < _said.length) {
        _say();
      }
      _heardUs = false;
    }
    if (rate == 16000) frame = _wbDec.decode(_wbEnc.encode(frame))!;
    final sending = DateTime.now().difference(_lastOurs) < const Duration(milliseconds: 100);
    final seq = _seq;
    _seq = (_seq + 1) & 0xff;
    if (!(sending && _rng.nextDouble() < lossWhileSending)) {
      for (final f in _conceal.take(seq, frame)) {
        _audio.add(f);
      }
    }
    final have = _kitBuf.length;
    if (have < _n && _played) _dryAt = _since.elapsedMicroseconds;
    _played = have >= _n;
    for (var i = 0; i < _n && _kitBuf.isNotEmpty; i++) {
      _kitBuf.removeFirst();
    }
  }

  @override
  void sendAudio(Int16List pcm) {
    received.addAll(pcm);
    // 펌웨어와 같은 셈: 바닥난 뒤 1초 안에 목소리가 또 오면 말 도중에 끊긴 것, 아니면 말이 끝난 것
    final dry = _dryAt;
    if (dry != null) {
      if (_since.elapsedMicroseconds - dry < 1000000) gaps++;
      _dryAt = null;
    }
    if (_kitBuf.length + pcm.length > _kitCap) {
      drops++;
    } else {
      _kitBuf.addAll(pcm);
    }
    _lastOurs = DateTime.now();
    _heardUs = true;
  }

  @override
  String takeWireReport() {
    final r = '가짜 회선 · 빠져서 메운 소리 틀 ${_conceal.lost}개';
    _conceal.lost = 0;
    return r;
  }

  @override
  void answer() => _connect();

  @override
  void hangUp() {
    _clock?.cancel();
    _emit('call 0');
    _emit('mic gaps $gaps drops $drops');
    _emit('audio 0 0');
  }

  /// 통화는 둔 채 폰이 소리 길만 닫는다(진짜 통화에서 말 도중에 있었던 일) — 시험이 부른다
  void dropAudio() {
    _emit('mic gaps $gaps drops $drops');
    _emit('audio 0 0');
  }

  int reopened = 0;
  @override
  void reopenAudio() {
    reopened++;
    _emit(rate == 16000 ? 'audio 3 60' : 'audio 2 60');
  }

  @override
  void dtmf(String keys) => _emit('dtmf $keys');

  void close() {
    _clock?.cancel();
    _events.close();
    _audio.close();
  }
}
