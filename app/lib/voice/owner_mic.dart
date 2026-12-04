import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'call_tap.dart';

/// 사람이 통화에 직접 말하는 입 — 맥 마이크를 16kHz 로 받아 [audio] 로 흘리고, 쉼으로 자른 말 덩이를 [segments] 로 낸다
/// (받아써 통화 줄로 남기면, 사람이 손을 뗀 뒤 대답 모델이 그 말을 알고 이어 간다).
class OwnerMic {
  static const rate = 16000;
  Process? _p;
  final _audio = StreamController<Int16List>.broadcast();
  final _segments = StreamController<Int16List>.broadcast();
  final _cut = Segmenter();
  int? _carry; // 홀수 바이트로 끊겨 온 앞 조각의 마지막 바이트

  Stream<Int16List> get audio => _audio.stream;
  Stream<Int16List> get segments => _segments.stream;

  /// 마이크를 못 열면 그 까닭
  Future<String?> start() async {
    try {
      final p = await Process.start(CallTap.sox, [
        '-q', '--buffer', '640', '-d', '-t', 'raw', '-r', '$rate', '-e', 'signed-integer', '-b', '16', '-c', '1', '-',
      ]);
      _p = p;
      p.stdout.listen(_bytes);
      unawaited(p.stderr.drain<void>());
      return null;
    } catch (e) {
      return '마이크를 못 연다($e)';
    }
  }

  void _bytes(List<int> b) {
    final all = _carry == null ? b : [_carry!, ...b];
    _carry = all.length.isOdd ? all.last : null;
    final n = all.length ~/ 2;
    if (n == 0) return;
    final pcm = Int16List(n);
    final bd = ByteData.sublistView(Uint8List.fromList(all));
    for (var i = 0; i < n; i++) {
      pcm[i] = bd.getInt16(i * 2, Endian.little);
    }
    _audio.add(pcm);
    for (final s in _cut.feed(pcm)) {
      _segments.add(s);
    }
  }

  Future<void> stop() async {
    _p?.kill();
    _p = null;
    final last = _cut.flush();
    if (last != null) _segments.add(last);
    await _audio.close();
    await _segments.close();
  }
}

/// 말 덩이 자르기 — 20ms 마다 소리 크기를 보고, 바닥 소음보다 12dB 넘게 크면 말로 본다. 말이 0.3초 넘게 있었고
/// 0.8초 조용하면 한 덩이로 낸다. 받아쓰기가 첫 소리를 잘라 먹지 않게 말 앞 0.2초를 붙인다.
class Segmenter {
  static const rate = OwnerMic.rate, frame = rate ~/ 50;
  final _frame = <int>[];
  final _seg = <int>[];
  final _pre = <int>[];
  double? _floor;
  int _speechFrames = 0, _quietFrames = 0;
  bool _on = false;

  List<Int16List> feed(Int16List pcm) {
    final out = <Int16List>[];
    for (final s in pcm) {
      _frame.add(s);
      if (_frame.length < frame) continue;
      final seg = _step();
      if (seg != null) out.add(seg);
      _frame.clear();
    }
    return out;
  }

  Int16List? _step() {
    var sum = 0.0;
    for (final s in _frame) {
      sum += s * s;
    }
    final db = 20 * log(max(1.0, sqrt(sum / _frame.length)) / 32768) / ln10;
    final floor = _floor ??= db;
    final speech = db > floor + 12 && db > -50;
    // 바닥 소음은 조용할 때 따라가고, 말로 보는 동안엔 아주 천천히(10초쯤)만 — 빨리 따라가면 긴 말 끝에서 바닥이 올라가
    // 뒷말을 놓치고, 안 따라가면 선풍기가 켜지는 것처럼 바닥이 오른 뒤로 끝없이 말로 본다
    _floor = db < floor ? db : floor + (db - floor) * (speech ? 0.002 : 0.05);
    if (!_on) {
      _pre.addAll(_frame);
      if (_pre.length > rate ~/ 5) _pre.removeRange(0, _pre.length - rate ~/ 5);
      if (!speech) return null;
      _on = true;
      // 앞 0.2초에 이 틀도 들어 있다
      _seg
        ..clear()
        ..addAll(_pre);
      _speechFrames = 1;
      _quietFrames = 0;
      return null;
    }
    _seg.addAll(_frame);
    if (speech) {
      _speechFrames++;
      _quietFrames = 0;
    } else {
      _quietFrames++;
    }
    // 15초 넘게 쉬지 않고 말하면 거기서 끊어 먼저 받아쓴다
    if (_quietFrames >= 40 || _seg.length >= rate * 15) return _close();
    return null;
  }

  Int16List? _close() {
    _on = false;
    _pre.clear();
    final keep = _speechFrames >= 15;
    final out = keep ? Int16List.fromList(_seg) : null;
    _seg.clear();
    return out;
  }

  /// 마이크를 닫을 때 말하던 덩이
  Int16List? flush() => _on ? _close() : null;
}
