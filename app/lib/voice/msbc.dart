import 'dart:math';
import 'dart:typed_data';

/// 광대역 핸즈프리(HFP 1.6 WBS)의 mSBC — 16kHz 모노, 15블록 × 8부대역, 라우드니스 배분, 비트풀 26, 틀 57바이트.
/// 키트는 폰과 주고받는 mSBC 틀을 풀지 않고 그대로 넘기니 풀고 짓는 일은 여기서 한다. ffmpeg 의 sbc(-msbc)와
/// 풀어 낸 소리가 ±3 안에서 같고, 지은 틀을 ffmpeg 이 풀면 ffmpeg 자신이 지은 것과 같은 음질(36.8dB)이다.
const msbcFrameBytes = 57;
const msbcFrameSamples = 120;

// A2DP 명세 8부대역 원형 필터(Proto_8_80). ESP-IDF 의 SBC 부호기 표(gas32CoeffFor8SBs)를 2^31 로 나눈 값
const _proto = <int>[
  0,
  336243,
  737137,
  1191037,
  1769353,
  2447970,
  3170548,
  3830503,
  4320362,
  4517704,
  4283253,
  3471542,
  1937362,
  -383981,
  -3542770,
  -7510125,
  12153672,
  17243030,
  22459338,
  27374475,
  31466060,
  34154783,
  34834003,
  32896036,
  27782383,
  19021498,
  6279423,
  -10556557,
  -31440035,
  -56070530,
  -83913220,
  -114218863,
  146026618,
  178208410,
  209541558,
  238793071,
  264708601,
  286183152,
  302265850,
  312222319,
  315583605,
  312222319,
  302265850,
  286183152,
  264708601,
  238793071,
  209541558,
  178208410,
  -146026618,
  -114218863,
  -83913220,
  -56070530,
  -31440035,
  -10556557,
  6279423,
  19021498,
  27782383,
  32896036,
  34834003,
  34154783,
  31466060,
  27374475,
  22459338,
  17243030,
  -12153672,
  -7510125,
  -3542770,
  -383981,
  1937362,
  3471542,
  4283253,
  4517704,
  4320362,
  3830503,
  3170548,
  2447970,
  1769353,
  1191037,
  737137,
  336243,
];
const _offset16k = [-2, 0, 0, 0, 0, 0, 0, 1];

final Float64List _c = Float64List.fromList([for (final v in _proto) v / 2147483648]);
// 합성 창은 원형 × (-8) — 부호가 반대면 풀어 낸 소리가 전혀 다르게 나온다(ffmpeg 대조)
final Float64List _d = Float64List.fromList([for (final v in _c) -8 * v]);
final List<Float64List> _analysis = [
  for (var i = 0; i < 8; i++) Float64List.fromList([for (var k = 0; k < 16; k++) cos((i + 0.5) * (k - 4) * pi / 8)]),
];
final List<Float64List> _synthesis = [
  for (var k = 0; k < 16; k++) Float64List.fromList([for (var i = 0; i < 8; i++) cos((i + 0.5) * (k + 4) * pi / 8)]),
];

int _crc8(Iterable<int> bits) {
  var crc = 0x0F;
  for (final b in bits) {
    final fb = ((crc >> 7) & 1) ^ b;
    crc = (crc << 1) & 0xFF;
    if (fb == 1) crc ^= 0x1D;
  }
  return crc;
}

Iterable<int> _crcBits(List<int> scale) sync* {
  for (var i = 0; i < 16; i++) {
    yield 0; // mSBC 머리의 둘째·셋째 바이트(예약, 0)
  }
  for (final s in scale) {
    for (var i = 3; i >= 0; i--) {
      yield (s >> i) & 1;
    }
  }
}

List<int> _allocate(List<int> scale) {
  const pool = 26;
  final need = [
    for (var sb = 0; sb < 8; sb++)
      if (scale[sb] == 0)
        -5
      else
        (scale[sb] - _offset16k[sb]) > 0 ? (scale[sb] - _offset16k[sb]) ~/ 2 : scale[sb] - _offset16k[sb],
  ];
  var bitcount = 0, slicecount = 0, bitslice = need.reduce(max) + 1;
  do {
    bitslice--;
    bitcount += slicecount;
    slicecount = 0;
    for (final n in need) {
      if (n > bitslice + 1 && n < bitslice + 16) {
        slicecount++;
      } else if (n == bitslice + 1) {
        slicecount += 2;
      }
    }
  } while (bitcount + slicecount < pool);
  if (bitcount + slicecount == pool) {
    bitcount += slicecount;
    bitslice--;
  }
  final bits = [for (final n in need) n < bitslice + 2 ? 0 : min(n - bitslice, 16)];
  for (var sb = 0; bitcount < pool && sb < 8; sb++) {
    if (bits[sb] >= 2 && bits[sb] < 16) {
      bits[sb]++;
      bitcount++;
    } else if (need[sb] == bitslice + 1 && pool > bitcount + 1) {
      bits[sb] = 2;
      bitcount += 2;
    }
  }
  for (var sb = 0; bitcount < pool && sb < 8; sb++) {
    if (bits[sb] < 16) {
      bits[sb]++;
      bitcount++;
    }
  }
  return bits;
}

class MsbcDecoder {
  final _v = Float64List(160);
  final _u = Float64List(80);

  /// 틀 하나를 120표본으로. 동기어·CRC 가 틀리면 null(빠진 틀로 다룬다)
  Int16List? decode(Uint8List f) {
    if (f.length < msbcFrameBytes || f[0] != 0xAD) return null;
    var pos = 32;
    int read(int n) {
      var v = 0;
      for (var i = 0; i < n; i++, pos++) {
        v = (v << 1) | ((f[pos >> 3] >> (7 - (pos & 7))) & 1);
      }
      return v;
    }

    final scale = [for (var sb = 0; sb < 8; sb++) read(4)];
    if (_crc8(_crcBits(scale)) != f[3]) return null;
    final bits = _allocate(scale);
    final out = Int16List(msbcFrameSamples);
    final s = Float64List(8);
    for (var blk = 0; blk < 15; blk++) {
      for (var sb = 0; sb < 8; sb++) {
        if (bits[sb] == 0) {
          s[sb] = 0;
          continue;
        }
        final levels = (1 << bits[sb]) - 1;
        s[sb] = (1 << (scale[sb] + 1)) * ((read(bits[sb]) * 2.0 + 1.0) / levels - 1.0);
      }
      _v.setRange(16, 160, Float64List.fromList(_v.sublist(0, 144)));
      for (var k = 0; k < 16; k++) {
        var acc = 0.0;
        for (var i = 0; i < 8; i++) {
          acc += _synthesis[k][i] * s[i];
        }
        _v[k] = acc;
      }
      for (var i = 0; i < 5; i++) {
        for (var j = 0; j < 8; j++) {
          _u[i * 16 + j] = _v[i * 32 + j];
          _u[i * 16 + j + 8] = _v[i * 32 + j + 24];
        }
      }
      for (var j = 0; j < 8; j++) {
        var acc = 0.0;
        for (var i = 0; i < 10; i++) {
          acc += _u[j + 8 * i] * _d[j + 8 * i];
        }
        out[blk * 8 + j] = acc.round().clamp(-32768, 32767);
      }
    }
    return out;
  }
}

class MsbcEncoder {
  final _x = Float64List(80);

  /// 120표본을 틀 하나(57바이트)로
  Uint8List encode(Int16List pcm) {
    final sub = List.generate(15, (_) => Float64List(8));
    final y = Float64List(16);
    for (var blk = 0; blk < 15; blk++) {
      _x.setRange(8, 80, Float64List.fromList(_x.sublist(0, 72)));
      for (var i = 0; i < 8; i++) {
        _x[7 - i] = pcm[blk * 8 + i].toDouble();
      }
      for (var i = 0; i < 16; i++) {
        var acc = 0.0;
        for (var k = 0; k < 5; k++) {
          acc += _c[i + 16 * k] * _x[i + 16 * k];
        }
        y[i] = acc;
      }
      for (var i = 0; i < 8; i++) {
        var acc = 0.0;
        for (var k = 0; k < 16; k++) {
          acc += _analysis[i][k] * y[k];
        }
        sub[blk][i] = acc;
      }
    }
    final scale = List.filled(8, 0);
    for (var sb = 0; sb < 8; sb++) {
      var peak = 0.0;
      for (var blk = 0; blk < 15; blk++) {
        peak = max(peak, sub[blk][sb].abs());
      }
      while (scale[sb] < 15 && peak >= (1 << (scale[sb] + 1))) {
        scale[sb]++;
      }
    }
    final bits = _allocate(scale);
    final out = Uint8List(msbcFrameBytes);
    out[0] = 0xAD;
    out[3] = _crc8(_crcBits(scale));
    var pos = 32;
    void put(int v, int n) {
      for (var i = n - 1; i >= 0; i--, pos++) {
        if ((v >> i) & 1 == 1) out[pos >> 3] |= 0x80 >> (pos & 7);
      }
    }

    for (final s in scale) {
      put(s, 4);
    }
    for (var blk = 0; blk < 15; blk++) {
      for (var sb = 0; sb < 8; sb++) {
        if (bits[sb] == 0) continue;
        final levels = (1 << bits[sb]) - 1;
        final q = ((sub[blk][sb] / (1 << (scale[sb] + 1)) + 1.0) * levels / 2.0).floor();
        put(q.clamp(0, levels), bits[sb]);
      }
    }
    return out;
  }
}
