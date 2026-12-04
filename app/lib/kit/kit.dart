import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_libserialport/flutter_libserialport.dart';

import '../config.dart';
import '../voice/msbc.dart';
import 'line.dart';
import 'link.dart';

/// ATOM 핸즈프리 키트 하나. 아이폰과의 HFP 는 키트가 맡고, 여기서는 명령·사건·통화 소리만 오간다.
class Kit implements PhoneLine {
  static const baud = 115200;

  final _Wire _wire;
  bool _closed = false;
  final _decoder = FrameDecoder();
  final _conceal = Concealer();
  int _rate = 8000;
  var _wbDec = MsbcDecoder();
  var _wbEnc = MsbcEncoder();
  final _wbPending = <int>[];

  @override
  int get rate => _rate;
  final _events = StreamController<KitEvent>.broadcast();
  final _audio = StreamController<Int16List>.broadcast();
  final _logs = StreamController<String>.broadcast();
  final _vcard = StreamController<Uint8List>.broadcast();
  StreamSubscription? _sub;

  // 비차단 쓰기는 OS 버퍼가 차면 앞부분만 쓰고 돌아온다. 남은 바이트를 버리면 틀이 잘려 키트가 그 틀과
  // 다음 틀 머리까지 잃고, 목소리가 그만큼 모자라 뚝뚝 끊긴다 — 남은 것은 모아 두었다 이어 쓴다
  final _tx = <int>[];
  Timer? _txRetry;
  int _txShort = 0;

  Kit._(this._wire);

  @override
  Stream<KitEvent> get events => _events.stream;
  @override
  Stream<Int16List> get audio => _audio.stream;
  Stream<String> get logs => _logs.stream;

  /// 연락처 vCard 조각들 — 「contacts」 사건이 오면 끝
  Stream<Uint8List> get vcard => _vcard.stream;
  String get name => _wire.name;

  /// 키트일 법한 USB 시리얼 이름 — CH9102·CP210x·CH34x 가 맥·리눅스·윈도우에서 붙는 이름들
  static List<String> candidates() => SerialPort.availablePorts.where((p) {
    final n = p.toLowerCase();
    return n.contains('usbserial') ||
        n.contains('wchusbserial') ||
        n.contains('slab_usbtouart') ||
        n.contains('ttyusb') ||
        n.contains('ttyacm') ||
        RegExp(r'^com\d+$').hasMatch(n);
  }).toList();

  /// 후보 포트를 열어 「hello」 가 오는 것을 키트로 삼는다. 포트를 열면 보드가 리셋되므로 통화 중에는 부르지 않는다.
  /// [Config.kitRemote] 가 있으면 다른 컴퓨터에 꽂힌 키트(bridge/kit_bridge.py)부터 본다.
  static Future<Kit?> find({Duration wait = const Duration(seconds: 4), bool serial = true}) async {
    final remote = Config.kitRemote;
    final tries = <Future<Kit?> Function()>[
      if (remote != null) () => Kit.connect(remote),
      if (serial)
        for (final name in candidates()) () async => Kit.open(name),
    ];
    for (final open in tries) {
      final kit = await open();
      if (kit == null) continue;
      try {
        kit.command('status');
        await kit.events.firstWhere((e) => e.name == 'hello').timeout(wait);
        return kit;
      } catch (_) {
        kit.close();
      }
    }
    return null;
  }

  static Future<Kit?> connect(String hostPort) async {
    final i = hostPort.lastIndexOf(':');
    try {
      final s = await Socket.connect(hostPort.substring(0, i), int.parse(hostPort.substring(i + 1)),
          timeout: const Duration(seconds: 2));
      s.setOption(SocketOption.tcpNoDelay, true);
      s.done.catchError((_) {});
      return Kit._(_SocketWire(s, 'tcp:$hostPort')).._listen();
    } catch (_) {
      return null;
    }
  }

  static Kit? open(String name) {
    final port = SerialPort(name);
    if (!port.openReadWrite()) {
      port.dispose();
      return null;
    }
    final c = SerialPortConfig()
      ..baudRate = baud
      ..bits = 8
      ..parity = SerialPortParity.none
      ..stopBits = 1
      ..setFlowControl(SerialPortFlowControl.none);
    port.config = c;
    return Kit._(_SerialWire(port)).._listen();
  }

  void _listen() => _sub = _wire.input.listen(_onBytes, onError: (_) => close(), onDone: close);

  void _onBytes(Uint8List chunk) {
    for (final f in _decoder.feed(chunk)) {
      switch (f.type) {
        case FrameType.event:
          final e = KitEvent.parse(f.text);
          // 「audio 3 …」 이면 폰이 광대역(mSBC)을, 「audio 2 …」 면 협대역(CVSD)을 골랐다
          if (e.name == 'audio' && (e.args.firstOrNull == '2' || e.args.firstOrNull == '3')) {
            _rate = e.args.first == '3' ? 16000 : 8000;
            _wbDec = MsbcDecoder();
            _wbEnc = MsbcEncoder();
            _wbPending.clear();
            _conceal.reset();
          }
          _events.add(e);
        case FrameType.audio:
          if (f.payload.isEmpty) break;
          for (final pcm in _conceal.take(f.payload[0], ulawDecode(Uint8List.sublistView(f.payload, 1)))) {
            _audio.add(pcm);
          }
        case FrameType.msbc:
          // 순번만 온 것은 폰 쪽에서 깨진 틀이고, CRC 가 틀리면 풀지 않는다 — 둘 다 다음 틀이 오면 메운다
          if (f.payload.length != 1 + msbcFrameBytes) break;
          final pcm = _wbDec.decode(Uint8List.sublistView(f.payload, 1));
          if (pcm == null) break;
          for (final p in _conceal.take(f.payload[0], pcm)) {
            _audio.add(p);
          }
        case FrameType.log:
          _logs.add(f.text);
        case FrameType.vcard:
          _vcard.add(f.payload);
      }
    }
  }

  void _write(Uint8List b) {
    if (_closed) return;
    if (_tx.isEmpty) {
      final n = _wire.write(b);
      if (n >= b.length) return;
      _txShort++;
      _tx.addAll(b.sublist(n < 0 ? 0 : n));
    } else {
      _tx.addAll(b);
    }
    _txRetry ??= Timer.periodic(const Duration(milliseconds: 4), (_) {
      final n = _closed ? _tx.length : _wire.write(Uint8List.fromList(_tx));
      if (n > 0) _tx.removeRange(0, n);
      if (_tx.isEmpty) {
        _txRetry?.cancel();
        _txRetry = null;
      }
    });
  }

  @override
  String takeWireReport() {
    final r = '시리얼 쓰기 밀림 $_txShort번 · 키트에서 온 깨진 바이트 ${_decoder.dropped} · 빠져서 메운 소리 틀 ${_conceal.lost}개';
    _txShort = 0;
    _decoder.dropped = 0;
    _conceal.lost = 0;
    return r;
  }

  void command(String line) => _write(encodeCommand(line));

  @override
  void dial(String number) => command('dial ${number.replaceAll(RegExp(r'[^0-9+*#]'), '')}');
  @override
  void answer() => command('answer');
  @override
  void hangUp() => command('hangup');
  @override
  void reopenAudio() => command('audio on');
  @override
  void dtmf(String keys) {
    for (final k in keys.split('')) {
      command('dtmf $k');
    }
  }

  /// 우리 목소리 한 조각([rate]). 키트는 폰에서 오는 소리 틀마다 하나씩 꺼내 보내므로 조금 앞서 채워 두면 된다.
  @override
  void sendAudio(Int16List pcm) {
    if (_rate == 16000) {
      // 120표본마다 mSBC 틀 하나, 줄 틀 하나에 네 개까지 싣는다. 모자란 꼬리는 다음 조각과 잇는다
      _wbPending.addAll(pcm);
      final batch = BytesBuilder(copy: false);
      var n = 0;
      while (_wbPending.length >= msbcFrameSamples) {
        batch.add(_wbEnc.encode(Int16List.fromList(_wbPending.sublist(0, msbcFrameSamples))));
        _wbPending.removeRange(0, msbcFrameSamples);
        if (++n == 4) {
          _write(encodeFrame(FrameType.msbc, batch.takeBytes()));
          n = 0;
        }
      }
      if (n > 0) _write(encodeFrame(FrameType.msbc, batch.takeBytes()));
      return;
    }
    for (var at = 0; at < pcm.length; at += 240) {
      final end = at + 240 < pcm.length ? at + 240 : pcm.length;
      _write(encodeFrame(FrameType.audio, ulawEncode(Int16List.sublistView(pcm, at, end))));
    }
  }

  void close() {
    if (_closed) return;
    _closed = true;
    _txRetry?.cancel();
    _sub?.cancel();
    _wire.close();
    _events.close();
    _audio.close();
    _logs.close();
    _vcard.close();
  }
}

/// 키트로 가는 줄 — 이 컴퓨터의 USB 시리얼이거나, 다른 컴퓨터에 꽂힌 키트를 그쪽 다리로 잇는 TCP
abstract class _Wire {
  String get name;
  Stream<Uint8List> get input;

  /// 쓴 바이트 수. 시리얼은 OS 버퍼가 차면 앞부분만 쓴다
  int write(Uint8List b);
  void close();
}

class _SerialWire implements _Wire {
  final SerialPort port;
  final SerialPortReader reader;
  _SerialWire(this.port) : reader = SerialPortReader(port);

  @override
  String get name => port.name ?? '';
  @override
  Stream<Uint8List> get input => reader.stream;
  @override
  int write(Uint8List b) => port.write(b);
  @override
  void close() {
    reader.close();
    if (port.isOpen) port.close();
    port.dispose();
  }
}

class _SocketWire implements _Wire {
  final Socket socket;
  @override
  final String name;
  _SocketWire(this.socket, this.name);

  @override
  Stream<Uint8List> get input => socket;
  @override
  int write(Uint8List b) {
    socket.add(b);
    return b.length;
  }

  @override
  void close() => socket.destroy();
}
