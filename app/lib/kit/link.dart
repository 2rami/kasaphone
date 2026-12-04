import 'dart:math' as math;
import 'dart:typed_data';

/// ATOM 키트와 USB 시리얼로 주고받는 틀. 펌웨어 `firmware/main/link.h` 와 같아야 한다.
///
///   0xA5 0x5A | 종류 1바이트 | 길이 2바이트(LE) | 내용 | 내용의 XOR
///
/// 키트를 꽂을 때 부트 ROM 이 같은 줄로 글을 흘리니, 받는 쪽은 매직 바이트로 다시 맞춘다.
class FrameType {
  static const command = 0x43; // 'C' 컴퓨터 → 키트, ASCII 「이름 인자…」
  static const event = 0x45; // 'E' 키트 → 컴퓨터, ASCII 「이름 인자…」
  static const audio = 0x41; // 'A' 양방향, G.711 μ-law 8kHz 모노(한 바이트 = 한 샘플). 키트→컴퓨터는 맨 앞 1바이트가 틀 순번
  static const log = 0x4C; // 'L' 키트 → 컴퓨터, 사람용 줄
  static const vcard = 0x56; // 'V' 키트 → 컴퓨터, 폰에서 받은 연락처 vCard 조각
  // 'M' 양방향 광대역 통화 소리(mSBC 57바이트 틀). 키트→컴퓨터는 순번 1바이트 + 틀 하나(폰이 깨진 틀을 주면 순번만),
  // 컴퓨터→키트는 틀 여러 개를 이어서
  static const msbc = 0x4D;
}

class Frame {
  final int type;
  final Uint8List payload;
  Frame(this.type, this.payload);

  String get text => String.fromCharCodes(payload);
}

const _m0 = 0xA5, _m1 = 0x5A;
const maxPayload = 4096;

/// 연락처 말고는 짧은 틀만 오간다. 줄이 깨져 길이 칸이 엉뚱한 큰 수가 되면 그만큼 바이트가 올 때까지
/// 기다리느라 뒤의 틀들이 0.5초씩 묶였다(키트의 USB 칩은 컴퓨터가 보내는 동안 반대쪽을 몇 % 흘린다)
int maxPayloadFor(int type) => type == FrameType.vcard ? maxPayload : 512;

Uint8List encodeFrame(int type, List<int> payload) {
  if (payload.length > maxPayload) {
    throw ArgumentError('내용이 너무 길다: ${payload.length}');
  }
  final out = Uint8List(payload.length + 6);
  out[0] = _m0;
  out[1] = _m1;
  out[2] = type;
  out[3] = payload.length & 0xff;
  out[4] = payload.length >> 8;
  var x = 0;
  for (var i = 0; i < payload.length; i++) {
    out[5 + i] = payload[i];
    x ^= payload[i];
  }
  out[5 + payload.length] = x;
  return out;
}

/// ATOM 의 USB 시리얼 칩은 115200 을 넘기면 글자가 깨져서, 16bit PCM(16kB/s) 대신 전화망 표준 μ-law(8kB/s)로 오간다.
Uint8List ulawEncode(Int16List pcm) {
  final out = Uint8List(pcm.length);
  for (var i = 0; i < pcm.length; i++) {
    final v = pcm[i];
    final sign = v < 0 ? 0x80 : 0;
    var s = sign != 0 ? -v : v;
    if (s > 32635) s = 32635;
    s += 0x84;
    var exp = 7;
    for (var mask = 0x4000; (s & mask) == 0 && exp > 0; mask >>= 1) {
      exp--;
    }
    out[i] = ~(sign | (exp << 4) | ((s >> (exp + 3)) & 0x0F)) & 0xff;
  }
  return out;
}

Int16List ulawDecode(List<int> bytes) {
  final out = Int16List(bytes.length);
  for (var i = 0; i < bytes.length; i++) {
    final u = ~bytes[i] & 0xff;
    final s = ((((u & 0x0F) << 3) + 0x84) << ((u >> 4) & 7)) - 0x84;
    out[i] = (u & 0x80) != 0 ? -s : s;
  }
  return out;
}

Uint8List encodeCommand(String line) => encodeFrame(FrameType.command, line.codeUnits);

class FrameDecoder {
  final _buf = BytesBuilder(copy: false);
  Uint8List _pending = Uint8List(0);
  int dropped = 0; // 맞추느라 버린 바이트 — 통화마다 세어 줄이 깨지는지 본다

  List<Frame> feed(List<int> chunk) {
    _buf.add(_pending);
    _buf.add(chunk);
    final b = _buf.takeBytes();
    final frames = <Frame>[];
    var i = 0;
    while (true) {
      while (i + 1 < b.length && !(b[i] == _m0 && b[i + 1] == _m1)) {
        i++;
        dropped++;
      }
      if (i + 5 > b.length) break;
      final type = b[i + 2];
      final len = b[i + 3] | (b[i + 4] << 8);
      if (len > maxPayloadFor(type)) {
        // 매직처럼 보였을 뿐인 쓰레기 — 한 바이트 넘기고 다시 찾는다
        i++;
        dropped++;
        continue;
      }
      if (i + 6 + len > b.length) break;
      var x = 0;
      for (var k = 0; k < len; k++) {
        x ^= b[i + 5 + k];
      }
      if (x != b[i + 5 + len]) {
        i++;
        dropped++;
        continue;
      }
      frames.add(Frame(type, Uint8List.fromList(b.sublist(i + 5, i + 5 + len))));
      i += 6 + len;
    }
    _pending = Uint8List.fromList(b.sublist(i < b.length ? i : b.length));
    return frames;
  }
}

/// 사건 한 줄 「이름 인자…」 를 나눈다.
class KitEvent {
  final String name;
  final List<String> args;
  KitEvent(this.name, this.args);

  factory KitEvent.parse(String line) {
    final parts = line.trim().split(RegExp(r'\s+'));
    return KitEvent(parts.first, parts.skip(1).toList());
  }

  @override
  String toString() => '$name ${args.join(' ')}'.trim();
}

/// 키트에서 온 소리 틀의 빈자리를 메운다. 키트의 USB 칩은 컴퓨터가 보내는 동안 이쪽 틀을 몇 % 흘리는데,
/// 빠진 채 이어 붙이면 귀(받아쓰기)가 듣는 소리가 군데군데 잘려 앞당겨지고 뚝뚝 튀어 엉뚱한 말로 받아썼다.
/// 빠진 자리는 앞 소리에서 찾은 한 주기를 이어 되풀이하며 줄이고, 다음 진짜 틀의 머리 1/4 은 이어 만든 소리에서
/// 겹쳐 넘긴다 — 시간이 어긋나지 않는다. 앞 틀을 통째로 되풀이하던 때는 틀 경계마다 파형이 끊겨 틱 소리가 났다
/// (실통화 녹음의 지지직. 같은 말소리 시험에서 이음매 고음이 원래보다 +4.6dB → -0.1dB).
class Concealer {
  int? _next;
  final _hist = <double>[];
  int lost = 0;

  /// 통화 소리가 새로 열리면 순번이 이어지지 않는다
  void reset() {
    _next = null;
    _hist.clear();
  }

  /// 순번과 소리로 내보낼 틀들(메운 것 + 받은 것)
  List<Int16List> take(int seq, Int16List pcm) {
    final n = pcm.length;
    final out = <Int16List>[];
    var cur = pcm;
    final next = _next;
    if (next != null && _hist.isNotEmpty) {
      final missing = (seq - next) & 0xff;
      // 0.25초 넘게 비었으면 통화 소리가 닫혔다 다시 열린 것이라 메우지 않는다
      if (missing > 0 && missing <= 32) {
        final p = _hist.length >= 4 * n ? _period(n) : math.min(n, _hist.length);
        final base = _hist.length - p;
        double syn(int i) => _hist[base + i % p] * math.pow(0.6, i / n);
        for (var k = 0; k < missing; k++) {
          out.add(Int16List.fromList([for (var i = k * n; i < (k + 1) * n; i++) syn(i).round()]));
        }
        cur = Int16List.fromList(pcm);
        final ov = n ~/ 4;
        for (var i = 0; i < ov; i++) {
          final r = i / ov;
          cur[i] = (syn(missing * n + i) * (1 - r) + pcm[i] * r).round();
        }
        lost += missing;
      }
    }
    _next = (seq + 1) & 0xff;
    out.add(cur);
    for (final f in out) {
      _hist.addAll(f.map((v) => v.toDouble()));
    }
    if (_hist.length > 6 * n) _hist.removeRange(0, _hist.length - 6 * n);
    return out;
  }

  /// 앞 소리의 주기(틀 길이의 1/3~2배 = 2.5~15ms, 사람 목소리 높이 범위). 말이 아니면 가장 닮은 거리를 쓴다
  int _period(int n) {
    final lo = n ~/ 3, hi = 2 * n, end = _hist.length;
    var best = -2.0, bp = hi;
    for (var p = lo; p <= hi; p++) {
      var ab = 0.0, aa = 0.0, bb = 0.0;
      for (var i = end - hi; i < end; i++) {
        final a = _hist[i], b = _hist[i - p];
        ab += a * b;
        aa += a * a;
        bb += b * b;
      }
      final c = ab / (math.sqrt(aa * bb) + 1e-9);
      if (c > best) {
        best = c;
        bp = p;
      }
    }
    return bp;
  }
}
