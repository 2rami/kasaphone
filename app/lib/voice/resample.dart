import 'dart:math';
import 'dart:typed_data';

/// 키트 8kHz ↔ 귀 16kHz ↔ 나쵸 목소리 44.1kHz. 조각마다 끊기지 않게 앞 조각의 꼬리를 들고 다닌다.
///
/// 낮은 쪽 나이퀴스트 위를 블랙먼 창 sinc 로 막는다. 이동 평균으로 내렸을 때는 5~9kHz 가 8~16dB 만
/// 줄어든 채 전화 대역(1~3kHz)으로 접혀 들어와, 받는 사람에게 쇳소리 섞인 어눌한 발음으로 들렸다.
class Resampler {
  final int from, to;
  // 빠르기 비율을 기약분수 _up/_down 으로 두고, 출력 표본이 입력 표본 사이 어디에 떨어지는지(위상 _up 가지)마다 커널을
  // 미리 계산해 둔다. 탭마다 커널 표를 보간하던 판은 44.1→16kHz 에서 6초짜리 소리에 2.4초가 걸려, 미리 구운 안내가
  // 한꺼번에 오면 그만큼 말을 늦게 시작했다.
  late final int _up, _down;
  late final int _half; // 커널 반폭(입력 표본 수)
  late final List<Float64List> _bank; // 위상마다 탭 2*_half 개, 합이 1
  Float64List _buf;
  int _len, _q, _p; // 쌓인 입력 수, 다음 출력의 기준 입력 자리와 위상

  Resampler(this.from, this.to) : _buf = Float64List(0), _len = 0, _q = 0, _p = 0 {
    final g = _gcd(from, to);
    _up = to ~/ g;
    _down = from ~/ g;
    final band = from < to ? from : to;
    // 전화 대역 3.4kHz(8kHz 기준)까지 통과, 나이퀴스트에서 막는다 — 비율로 잡아 다른 속도에도 맞는다
    final pass = 0.425 * band, stop = 0.5 * band;
    final fc = (pass + stop) / 2 / from;
    _half = (5.5 / ((stop - pass) / from) / 2).ceil();
    _bank = [
      for (var ph = 0; ph < _up; ph++) _taps(fc, ph / _up),
    ];
    _buf = Float64List(_half);
    _len = _half;
    _q = _half;
  }

  Float64List _taps(double fc, double frac) {
    final t = Float64List(2 * _half);
    var sum = 0.0;
    for (var j = 0; j < 2 * _half; j++) {
      final d = ((j - _half + 1) - frac).abs();
      if (d > _half) continue;
      final x = 2 * fc * d;
      final sinc = x == 0 ? 1.0 : sin(pi * x) / (pi * x);
      final w = 0.42 + 0.5 * cos(pi * d / _half) + 0.08 * cos(2 * pi * d / _half);
      t[j] = sinc * w;
      sum += t[j];
    }
    for (var j = 0; j < t.length; j++) {
      t[j] /= sum;
    }
    return t;
  }

  static int _gcd(int a, int b) => b == 0 ? a : _gcd(b, a % b);

  Int16List process(Int16List input) {
    if (_len + input.length > _buf.length) {
      final grown = Float64List(max(_buf.length * 2, _len + input.length));
      grown.setRange(0, _len, _buf);
      _buf = grown;
    }
    for (var i = 0; i < input.length; i++) {
      _buf[_len + i] = input[i].toDouble();
    }
    _len += input.length;
    final out = Int16List((((_len - _q - _half) * _up) ~/ _down + 2).clamp(0, 1 << 30));
    var n = 0;
    final buf = _buf, taps = 2 * _half;
    while (_q + _half < _len) {
      final h = _bank[_p];
      final base = _q - _half + 1;
      var acc = 0.0;
      for (var j = 0; j < taps; j++) {
        acc += buf[base + j] * h[j];
      }
      out[n++] = acc.round().clamp(-32768, 32767);
      _p += _down;
      _q += _p ~/ _up;
      _p %= _up;
    }
    // 다음 조각에 쓸 꼬리(커널 반폭)만 남기고 앞을 버린다
    final drop = _q - _half + 1;
    if (drop > 0) {
      _buf.setRange(0, _len - drop, _buf, drop);
      _len -= drop;
      _q -= drop;
    }
    return Int16List.sublistView(out, 0, n);
  }
}

Int16List pcmFromBytes(List<int> bytes) {
  final b = bytes is Uint8List ? bytes : Uint8List.fromList(bytes);
  final copy = Uint8List.fromList(b.sublist(0, b.length & ~1));
  return Int16List.view(copy.buffer);
}

Uint8List pcmToBytes(Int16List pcm) => pcm.buffer.asUint8List(pcm.offsetInBytes, pcm.lengthInBytes);
