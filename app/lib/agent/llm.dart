import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import '../config.dart';

/// 빠른 모델(OpenGateway) — 통화 중 대답을 짓고, 대답이 늦을 때 틀 맞장구를 고른다
class Llm {
  /// 늦으면 쓸모없는 통화 대답 — [limit] 안에 못 오면 null
  static Future<String?> chat(String model, List<Map<String, String>> messages,
      {Duration limit = const Duration(seconds: 3), int maxTokens = 120}) async {
    final m = await _complete({'model': model, 'max_tokens': maxTokens, 'messages': messages}, limit);
    final text = (m?['content'] as String? ?? '').trim();
    return text.isEmpty ? null : text;
  }

  /// 도구를 쥔 대답 — 할 말과 부를 도구들(이름, 인자). [mustCall] 이면 도구를 꼭 부르게 한다. [limit] 안에 못 오면 null
  static Future<({String text, List<(String, Map<String, dynamic>)> calls})?> chatTools(
      String model, List<Map<String, String>> messages, List<Map<String, dynamic>> tools,
      {Duration limit = const Duration(seconds: 3), int maxTokens = 160, bool mustCall = false}) async {
    final m = await _complete({
      'model': model,
      'max_tokens': maxTokens,
      'messages': messages,
      if (tools.isNotEmpty) 'tools': tools,
      if (mustCall && tools.isNotEmpty) 'tool_choice': 'required',
    }, limit);
    if (m == null) return null;
    final calls = <(String, Map<String, dynamic>)>[];
    for (final c in (m['tool_calls'] as List? ?? [])) {
      final f = (c as Map)['function'] as Map;
      try {
        calls.add((f['name'] as String, (jsonDecode(f['arguments'] as String? ?? '{}') as Map).cast<String, dynamic>()));
      } catch (_) {}
    }
    return (text: (m['content'] as String? ?? '').trim(), calls: calls);
  }

  static Future<Map?> _complete(Map<String, dynamic> body, Duration limit) async {
    final key = Config.openGatewayKey;
    if (key == null) return null;
    // 생각 단계를 켜면 짧은 대답에도 1초 넘게 걸리고 글이 비어 오기도 했다
    final model = body['model'] as String;
    if (model.contains('deepseek') || model.contains('glm')) body['thinking'] = {'type': 'disabled'};
    try {
      final r = await http
          .post(Uri.parse('https://apis.opengateway.ai/v1/chat/completions'),
              headers: {'Authorization': 'Bearer $key', 'Content-Type': 'application/json'},
              body: jsonEncode(body))
          .timeout(limit);
      return ((jsonDecode(utf8.decode(r.bodyBytes)) as Map)['choices'] as List)[0]['message'] as Map;
    } catch (_) {
      return null;
    }
  }

  /// 판정 모델(Jev)이 보기 하나를 고른다 — 고른 보기의 확률이 [atLeast] 밑이거나 [limit] 안에 못 오면 null
  static Future<String?> choose(String state, String instructions, Map<String, String> criteria,
      {double atLeast = 0.7, Duration limit = const Duration(milliseconds: 800)}) async {
    final d = await decide(state, instructions, criteria, limit: limit);
    return d != null && d.$2 >= atLeast ? d.$1 : null;
  }

  /// 판정 모델(Jev)이 고른 보기와 그 확률. [limit] 안에 못 오면 null
  static Future<(String, double)?> decide(String state, String instructions, Map<String, String> criteria,
      {Duration limit = const Duration(milliseconds: 800)}) async {
    final key = Config.openGatewayKey;
    final model = Config.judgeModel;
    if (key == null || model == null) return null;
    try {
      final r = await http
          .post(Uri.parse('https://apis.opengateway.ai/v1/decisions'),
              headers: {'Authorization': 'Bearer $key', 'Content-Type': 'application/json'},
              body: jsonEncode({
                'model': model,
                'state': state,
                'questions': {
                  'act': {'type': 'choice', 'instructions': instructions, 'criteria': criteria}
                },
              }))
          .timeout(limit);
      final a = (jsonDecode(utf8.decode(r.bodyBytes)) as Map)['answers']['act'] as Map;
      final choice = a['choice'] as String?;
      if (choice == null) return null;
      return (choice, ((a['probabilities'] as Map?)?[choice] as num?)?.toDouble() ?? 0);
    } catch (_) {
      return null;
    }
  }

  /// 사람이 통화에 직접 한 말(16kHz 모노)을 받아쓴다 — 통합 귀와 같은 OpenGateway Qwen3-ASR. 못 하면 null
  static Future<String?> transcribe(Int16List pcm, {Duration limit = const Duration(seconds: 8)}) async {
    final key = Config.openGatewayKey;
    final model = Config.asrModel;
    if (key == null || model == null) return null;
    final req = http.MultipartRequest('POST', Uri.parse('https://apis.opengateway.ai/v1/audio/transcriptions'))
      ..headers['Authorization'] = 'Bearer $key'
      ..fields['model'] = model
      ..fields['language'] = 'ko'
      ..files.add(http.MultipartFile.fromBytes('file', wav(pcm, 16000), filename: 'owner.wav'));
    try {
      final r = await http.Response.fromStream(await req.send().timeout(limit));
      final t = ((jsonDecode(utf8.decode(r.bodyBytes)) as Map)['text'] as String? ?? '').trim();
      return t.isEmpty ? null : t;
    } catch (_) {
      return null;
    }
  }

  static Uint8List wav(Int16List pcm, int rate) {
    final b = ByteData(44 + pcm.length * 2);
    void text(int at, String s) {
      for (var i = 0; i < s.length; i++) {
        b.setUint8(at + i, s.codeUnitAt(i));
      }
    }

    text(0, 'RIFF');
    b.setUint32(4, 36 + pcm.length * 2, Endian.little);
    text(8, 'WAVEfmt ');
    b.setUint32(16, 16, Endian.little);
    b.setUint16(20, 1, Endian.little);
    b.setUint16(22, 1, Endian.little);
    b.setUint32(24, rate, Endian.little);
    b.setUint32(28, rate * 2, Endian.little);
    b.setUint16(32, 2, Endian.little);
    b.setUint16(34, 16, Endian.little);
    text(36, 'data');
    b.setUint32(40, pcm.length * 2, Endian.little);
    for (var i = 0; i < pcm.length; i++) {
      b.setInt16(44 + i * 2, pcm[i], Endian.little);
    }
    return b.buffer.asUint8List();
  }
}
