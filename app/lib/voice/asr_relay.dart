import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import '../config.dart';

/// 음성 서버의 받아쓰기 요청을 이 기기의 OpenGateway 중계로 받는다.
/// 키를 공유 서버에 둘 필요 없이 모델 이름을 바꿔 요청을 전달할 수 있다.
class AsrRelay {
  HttpServer? _server;
  Process? _tunnel;
  bool _closed = false;

  Future<void> start() async {
    if (Config.asrModel == null) return;
    try {
      _server = await HttpServer.bind(InternetAddress.loopbackIPv4, Config.asrRelayPort);
    } on SocketException {
      return; // 앱이 이미 하나 떠 있다
    }
    _server!.listen(_handle);
    unawaited(_keepTunnel());
  }

  // 8021 에 진짜 Qwen3-ASR 이 떠 있으면 원격 열기가 실패한다 — 그동안은 그쪽을 쓰고, 30초마다 다시 해 본다
  Future<void> _keepTunnel() async {
    while (!_closed) {
      final p = await Process.start('ssh', [
        '-N', '-o', 'BatchMode=yes', '-o', 'ExitOnForwardFailure=yes', '-o', 'ServerAliveInterval=15',
        '-R', '127.0.0.1:${Config.earAsrPort}:127.0.0.1:${Config.asrRelayPort}', Config.voiceHost,
      ]);
      _tunnel = p;
      await p.exitCode;
      if (!_closed) await Future.delayed(const Duration(seconds: 30));
    }
  }

  void close() {
    _closed = true;
    _tunnel?.kill();
    _server?.close(force: true);
  }

  Future<void> _handle(HttpRequest req) async {
    var code = 200;
    List<int> out;
    try {
      if (req.method == 'GET' && req.uri.path == '/v1/models') {
        out = utf8.encode(jsonEncode({
          'data': [
            {'id': Config.earAsrModel}
          ]
        }));
      } else if (req.method == 'POST' && req.uri.path == '/v1/audio/transcriptions') {
        final r = await _forward(req);
        code = r.statusCode;
        out = r.bodyBytes;
      } else {
        code = 404;
        out = utf8.encode('{"error":"모르는 요청"}');
      }
    } catch (e) {
      code = 502;
      out = utf8.encode(jsonEncode({'error': '$e'}));
    }
    req.response
      ..statusCode = code
      ..headers.contentType = ContentType.json
      ..add(out);
    await req.response.close();
  }

  // 귀는 모델 이름을 Qwen/Qwen3-ASR-1.7B 로 보내는데 OpenGateway 에선 그 이름이 없다(model_not_found) — 이름을 바꿔 다시 싼다
  Future<http.Response> _forward(HttpRequest req) async {
    final key = Config.openGatewayKey;
    if (key == null) throw StateError('OpenGateway 키가 없다');
    final model = Config.asrModel;
    if (model == null) throw StateError('OpenGateway 받아쓰기 모델이 없다');
    final boundary = req.headers.contentType?.parameters['boundary'];
    if (boundary == null) throw StateError('multipart 가 아니다');
    final body = BytesBuilder(copy: false);
    await for (final chunk in req) {
      body.add(chunk);
    }
    final out = http.MultipartRequest('POST', Uri.parse('https://apis.opengateway.ai/v1/audio/transcriptions'))
      ..headers['Authorization'] = 'Bearer $key';
    for (final part in parseMultipart(body.takeBytes(), boundary)) {
      if (part.filename != null) {
        out.files.add(http.MultipartFile.fromBytes(part.name, part.data, filename: part.filename));
      } else {
        out.fields[part.name] = part.name == 'model' ? model : utf8.decode(part.data);
      }
    }
    return http.Response.fromStream(await out.send().timeout(const Duration(seconds: 8)));
  }
}

class Part {
  final String name;
  final String? filename;
  final Uint8List data;
  Part(this.name, this.filename, this.data);
}

/// multipart/form-data 본문을 칸으로 가른다 — 귀가 보내는 칸(model·language·temperature·prompt·file)만 다루면 되니 작게 짰다
List<Part> parseMultipart(Uint8List body, String boundary) {
  final delim = ascii.encode('--$boundary');
  final parts = <Part>[];
  var at = _find(body, delim, 0);
  while (at >= 0) {
    var start = at + delim.length;
    if (start + 2 <= body.length && body[start] == 45 && body[start + 1] == 45) break; // 「--」 끝 표시
    start += 2; // CRLF
    final next = _find(body, delim, start);
    if (next < 0) break;
    final headEnd = _find(body, ascii.encode('\r\n\r\n'), start);
    if (headEnd < 0 || headEnd > next) break;
    final head = utf8.decode(body.sublist(start, headEnd));
    final name = RegExp(r'name="([^"]*)"').firstMatch(head)?.group(1);
    final filename = RegExp(r'filename="([^"]*)"').firstMatch(head)?.group(1);
    if (name != null) parts.add(Part(name, filename, Uint8List.sublistView(body, headEnd + 4, next - 2)));
    at = next;
  }
  return parts;
}

int _find(Uint8List hay, List<int> needle, int from) {
  outer:
  for (var i = from; i <= hay.length - needle.length; i++) {
    for (var j = 0; j < needle.length; j++) {
      if (hay[i + j] != needle[j]) continue outer;
    }
    return i;
  }
  return -1;
}
