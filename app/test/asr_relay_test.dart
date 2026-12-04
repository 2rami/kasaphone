import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:kasaphone/voice/asr_relay.dart';

void main() {
  test('귀가 보내는 multipart 를 칸으로 가른다', () async {
    final wav = Uint8List.fromList(List.generate(300, (i) => i % 256));
    final req = http.MultipartRequest('POST', Uri.parse('http://x/v1/audio/transcriptions'))
      ..fields.addAll({'model': 'Qwen/Qwen3-ASR-1.7B', 'language': 'ko', 'prompt': '나쵸, 사용자'})
      ..files.add(http.MultipartFile.fromBytes('file', wav, filename: 'a.wav'));
    final body = await req.finalize().toBytes();
    final boundary = req.headers['content-type']!.split('boundary=').last;
    final parts = parseMultipart(body, boundary);
    final fields = {for (final p in parts.where((p) => p.filename == null)) p.name: utf8.decode(p.data)};
    expect(fields, {'model': 'Qwen/Qwen3-ASR-1.7B', 'language': 'ko', 'prompt': '나쵸, 사용자'});
    final file = parts.singleWhere((p) => p.filename != null);
    expect(file.filename, 'a.wav');
    expect(file.data, wav);
  });
}
