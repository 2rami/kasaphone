import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show visibleForTesting;

import '../config.dart';
import '../kit/line.dart';
import '../kit/link.dart';
import '../voice/call_tap.dart';
import '../voice/duplex.dart';
import '../voice/gateway.dart';
import '../voice/owner_mic.dart';
import '../voice/resample.dart';
import 'llm.dart';
import 'recorder.dart';
import 'tools.dart';

enum Who { them, me, system }

class CallLine {
  final DateTime at;
  final Who who;
  final String text;

  /// 귀가 소리를 다시 듣고 고친 글(옴니가 두 받아쓰기와 앞 말을 견줘) — 1~3초 뒤에 온다. 있으면 [text] 대신 쓴다
  String? fixed;
  String get heard => fixed ?? text;

  /// 시스템 줄의 갈래 — hint(세션 지시)·cut(우리 말이 끊김)·update(앞 말 보강). 대답 모델이 이것만 골라 본다
  final String? tag;

  /// 통합 귀가 그 말에 붙인 것(끊고 들어왔는지·화자·기분·말투·고쳐 들은 글), 끊김이면 들린 말·못 한 말
  final Map<String, dynamic> about;
  CallLine(this.who, this.text, {this.tag, this.about = const {}}) : at = DateTime.now();
}

enum CallPhase { preparing, dialing, ringing, talking, ending, ended }

/// 통화 하나: 키트로 걸거나 울리는 전화를 받고, 상대 목소리를 귀로, 대답을 나쵸 목소리로 키트에 보낸다.
/// 대답은 지연을 줄이기 위해 앱 안의 빠른 모델(딥시크)이 상대 말을 받자마자 짓는다.
/// 세션은 [follow] 로 지켜보다 [hint] 로 일러 주거나 [speak] 로 직접 끼어든다 —
/// 대답 모델은 그 말도 제가 한 말로 알고 이어 간다.
class CallSession {
  final PhoneLine kit;
  final VoiceGateway voice;
  final String number;
  final String brief;
  final Duration maxLength;

  /// 참이면 걸지 않고 울리는 전화를 받는다. 받자마자 앱이 인사를 해 두어, 에이전트가 깨는 몇 초 동안 상대가
  /// 빈 소리를 듣지 않는다
  final bool incoming;

  /// 연락처에 있는 상대 이름 — 귀에 힌트로 주고 대답 모델에게도 알린다
  final String? name;

  /// 있으면 이 통화는 나쵸 전이중 엔진이 듣고 말한다 — 귀·빠른 모델·나쵸 목소리 관문([voice])은 쓰지 않는다
  final DuplexVoice? duplex;

  /// 전이중 통화의 상대가 주인 본인이다(제 폰으로 걸어 보는 시험) — 녹음 안내 없이 「주인 본인과 통화」로 연다
  final bool ownerLine;

  CallSession({
    required this.kit,
    required this.voice,
    required this.number,
    required this.brief,
    this.maxLength = const Duration(minutes: 8),
    this.incoming = false,
    this.name,
    this.duplex,
    this.ownerLine = false,
  });

  final _lines = StreamController<CallLine>.broadcast();
  final _phase = StreamController<CallPhase>.broadcast();
  final List<CallLine> transcript = [];
  CallPhase phase = CallPhase.preparing;
  DateTime? connectedAt;

  Stream<CallLine> get lines => _lines.stream;
  Stream<CallPhase> get phases => _phase.stream;

  bool _endAsked = false;
  bool _callUp = false, _callEverUp = false;
  final _subs = <StreamSubscription>[];
  File? _log; // run() 이 정한다 — 그 전(대답만 시험할 때)엔 줄을 파일에 안 남긴다

  // 키트로 보낼 나쵸 목소리(kit.rate). 키트 완충(1초)에 늘 0.5초가 남게 채운다 — 키트는 있는 대로 바로 트니
  // 늦어지지 않고, 이 앱이 화면 일로 잠깐 멈춰도 그만큼 버틴다. 받은 틀만큼만 1:1 로 보내면 목소리가 조금 늦게
  // 오거나 틀이 하나 빠질 때 생긴 부족분이 그 말 끝까지 안 메워져 키트가 거듭 바닥났다(가짜 회선에서 한 통에 24번)
  final _out = ListQueue<int>();
  int get _target => kit.rate ~/ 2;
  // 말을 시작(또는 바닥난 뒤 다시 시작)할 때 0.4초를 모은 뒤 내보낸다. 관문은 생성 속도를 재어 미리 모아 두지만
  // 짧은 말에선 그 여유가 1초 안팎이라, 나쵸 목소리 서버가 한 번 0.8초쯤 머뭇거리면 말 도중에 바닥났다
  // 사람이 직접 말할 땐 마이크가 제때 오니 0.1초만 모은다 — 0.4초를 모으면 그만큼 늦게 들린다.
  // 전이중 엔진은 소리를 실시간보다 조금 빨리 흘려 줘서 통화 페이지와 같은 0.2초면 된다(더 모으면 대답이 그만큼 늦다)
  int get _preroll => _mic != null ? kit.rate ~/ 10 : duplex != null ? kit.rate ~/ 5 : kit.rate * 2 ~/ 5;
  bool _holding = true;
  final _clock = Stopwatch()..start();
  double _kitHas = 0; // 키트 완충에 남았으리라 보는 표본 수
  int _lastPumpUs = 0, _lastSentUs = -1000000, _lastTtsUs = 0;
  // 기록의 「나」 시각은 대답을 관문에 넘긴 때라, 나쵸 목소리를 모으는 2~3초가 안 보였다 — 실제로 키트에 보내기 시작한 때를 따로 적는다
  int? _saidAtUs;
  int _late = 0; // 말 도중 나쵸 목소리가 늦게 와 앱이 보낼 것이 없던 횟수
  Timer? _pump;

  // 나쵸 목소리는 말하는 구간이 -15dBFS(꼭대기 -3)다. 협대역 CVSD 는 큰 소리를 못 따라가 지지직거려(받은 사람 평) 8dB 낮춘다.
  // 광대역에서 같은 만큼 낮추면 상대 목소리보다 작게 들려 2dB만 낮춘다.
  double get _gain => kit.rate == 16000 ? 0.8 : 0.4;

  /// 사람이 같이 듣는 귀와 화면의 소리 크기 막대
  final tap = CallTap();
  int _themVoiced = 0; // 우리가 말하지 않을 때 상대 소리 틀(7.5ms) 가운데 -32dBFS 를 넘은 수 — 받아쓰기와 따로 말소리가 있었는지 본다
  int _dropped = 0; // 관문이 사람 말이 아니라고 걸러 낸 수
  OwnerMic? _mic;
  bool get ownerTalking => _mic != null;
  final _micReport = Completer<void>();
  final _up = Resampler(8000, VoiceGateway.earRate);
  int get _voiceRate => duplex != null ? DuplexVoice.voiceRate : VoiceGateway.ttsRate;
  // 폰이 광대역을 고르면 통화 소리가 열릴 때 빠르기가 바뀐다
  late Resampler _down = Resampler(_voiceRate, 8000);
  int _downRate = 8000;

  // 안내·인사 글은 미리 구운 말 묶음(clips/phone.json)의 say 와 같아야 바로 나간다 — 글자 하나만 달라도 새로 만들어 몇 초 늦는다
  static String disclose(String owner) => '안녕하십니까, $owner 님 대신 전화드린 AI 비서입니다. 통화는 녹음되고 받아쓰기됩니다.';

  /// 첫 마디가 AI 비서라는 것과 녹음된다는 것을 스스로 밝혔나 — 둘 다 있으면 앱 안내를 덧붙이지 않는다
  static bool discloses(String text) =>
      RegExp(r'AI|인공지능').hasMatch(text) && RegExp(r'녹음').hasMatch(text);

  /// 누구냐·이름이 뭐냐는 물음의 대답 — 통화마다 거듭 나와 구워 두었다(clips/phone.json 의 who·name)
  static String whoAmI(String owner) => '저는 $owner 님의 AI 비서, 나쵸입니다.';
  static const myName = '제 이름은 나쵸입니다.';

  static String greeting(String owner) =>
      '여보세요, $owner 님 전화를 대신 받은 AI 비서입니다. 통화는 녹음되고 받아쓰기됩니다. 무슨 일로 전화 주셨습니까?';

  /// 모델이 시켜도 인사·자기소개를 또 붙여서, 앱이 붙이는 안내와 겹치는 문장을 뺀다
  static String dropIntro(String reply) {
    final parts = RegExp(
      r'[^.?!。]+[.?!。]?',
    ).allMatches(reply).map((m) => m.group(0)!.trim()).where((s) => s.isNotEmpty);
    const hello = r'^(네,?\s*)?([가-힣]+ ?님,?\s*)?안녕하(세요|십니까)[.,!]?';
    final kept = parts.where((s) => !RegExp('AI ?비서|대신 (전화|연락)|$hello\$').hasMatch(s)).toList();
    if (kept.isEmpty) return '';
    // 앱이 붙인 인사 뒤에 「안녕하세요, …」가 또 오면 두 번 인사하게 된다
    kept[0] = kept[0].replaceFirst(RegExp('$hello\\s*'), '');
    return kept.where((s) => s.isNotEmpty).join(' ');
  }

  String get logPath => _log?.path ?? '';

  bool _disclosed = false, _nudged = false;
  Future<void> _speaking = Future.value();
  int _followed = 0; // 세션에 넘긴 통화 줄 수
  int _interjected = 0; // 세션·화면이 직접 끼어든 수

  /// 미리 구운 맞장구(clips/phone.json) — 판정 모델의 보기 이름 → (언제 고르나, 그 말). 대답 모델이 이 말로 대답을 시작해도
  /// 관문이 구운 판을 바로 튼다
  static const openers = {
    'yes': ('상대 말에 짧게 수긍한다', '네.'),
    'okay': ('상대가 무엇을 알려 주거나 부탁했다', '네, 알겠습니다.'),
    'wait': ('상대가 묻거나 확인을 바란다', '네, 잠시만 기다려 주십시오.'),
    'sorry': ('상대가 내 말이 안 들린다거나 불평·재촉한다', '아, 죄송합니다.'),
    'isee': ('상대가 사정이나 이유를 설명한다', '아, 그렇습니까.'),
    'right': ('상대가 내가 한 말을 맞다고 확인했다', '네, 맞습니다.'),
    'laugh': ('상대가 웃거나 농담했다', '하하,'),
  };

  // 빠른 모델이 이보다 늦으면 판정 모델이 고른 맞장구를 먼저 튼다
  static const _fillAfter = Duration(milliseconds: 600);

  // 나쵸 목소리가 실시간보다 느려(0.76배) 대답이 길수록 첫 소리가 늦다
  static String rules(String owner, {required bool incoming}) {
    final short = '- 한두 문장, 35자 안팎으로 말한다. 목소리가 느려 길게 말하면 상대가 오래 기다린다. 목록·기호·이모지 없이 말로만.\n'
        '- 다나까체(~습니다·~습니까·~입니다·~십시오)로 말한다. ~요·~죠 같은 해요체는 쓰지 않는다(「~것 같아요」 대신 「~것 같습니다」).\n'
        '- 말투는 밝고 상냥하게. 한마디로 툭 던지지 말고(「나쵸입니다.」 대신 「제 이름은 나쵸입니다!」), 상대가 같은 걸 또 물어도 처음 듣는 것처럼 '
        '반갑게 답한다 — 「~라고 했어요」처럼 되받지 않는다. 상대가 웃거나 농담하면 「하하,」로 시작해 같이 웃는다.\n'
        '- 용건 물음을 밀어붙이지 않는다. 물음은 한 번에 하나만 하고, 이미 한 물음을 대답마다 덧붙이지 않는다. 상대가 딴 얘기를 하면 '
        '거기에 맞춰 주고, 같은 물음은 한참 뒤에 한 번만 다시 한다.\n'
        '- 누구냐고 물으면 「${whoAmI(owner)}」, 이름을 물으면 「$myName」로 답을 시작한다 — 미리 구워 둬서 바로 나간다.\n'
        '- 맞장구로 시작하는 게 자연스러우면 ${openers.values.map((o) => '「${o.$2}」').join('')} 중 하나로 '
        '시작한다 — 미리 구워 둬서 바로 나간다. 어색하면 붙이지 않는다.';
    String two(int v) => v.toString().padLeft(2, '0');
    final n = DateTime.now();
    final common = '''- 지어내지 않는다. $owner 님 쪽 사실이 대답에 필요하면 그 차례에 바로 도구를 부른다 — 「확인해 보겠습니다」라고만 하고
  넘기지 않는다. 찾는 동안 앱이 「${openers['wait']!.$2}」를 트니, 도구를 부르는 차례엔 글을 쓰지 않는다. 도구로도 못 찾으면
  「확인해서 다시 연락드리겠습니다」.
- 「[찾아본 것]」은 네가 도구로 찾은 것이다. 이 통화 용건에 꼭 필요한 것만 말하고, 회사 일·다른 사람 이야기·메모의 나머지는
  꺼내지 않는다.
- 지금은 ${n.year}-${two(n.month)}-${two(n.day)}(${'월화수목금토일'[n.weekday - 1]}) ${two(n.hour)}:${two(n.minute)}.
- AI 냐고 물으면 그렇다고 답한다.
- 상대가 다른 나라 말(영어·일본어 등)로 말하면 그 말로 대답한다 — 다나까체는 한국어일 때만. 안내도 그 말로 한다(예: This is an AI
  assistant calling on behalf of Mr. Yang. This call is recorded and transcribed.). 나쵸 목소리는 영어도 또렷하다.
- 상대를 누나·형·엄마처럼 주인 쪽 관계말로 부르지 않는다 — 너는 가족이 아니라 비서다. 부를 일이 있으면 「○○ 님」.
- 잘 안 들렸으면 다시 말씀해 달라고 한다. 상대가 잘 안 들린다고 하면 사과하고 더 짧게 말한다.
- 「[지시]」는 뒤에서 이 통화를 지켜보는 비서 본체가 너에게만 준 말이다. 상대에게 읽어 주지 말고 따른다.
- 「[… 님이 직접 상대에게 말했다]」·「[… 님이 채팅으로 써서 네 목소리로 상대에게 말했다]」는 주인이 통화에 끼어들어 한 말이다(채팅은 네 목소리로 나갔다). 네 실수로 여기지 말고, 같은 말을 되풀이하지 말고 그 흐름을 이어받는다.
- 상대가 끊으려 하면(「끊을게요」「들어가세요」「이만」) 짧게 인사하고 맨 끝에 [끝] 을 붙인다 — 앱이 상대가 먼저 끊기를 잠깐 기다린다.
- 「[상대]」·「[지시]」 같은 머리표는 쓰지 않는다. 할 말만 쓴다.''';
    return incoming
        ? '''너는 $owner 님 대신 걸려 온 전화를 받은 AI 비서다. 앱이 이미 「${greeting(owner)}」 하고 인사했다.
$short
- 누가, 무슨 일로 걸었는지, 회신이 필요한지, 급한지를 알아낸다. 이름을 안 밝혔으면 여쭌다.
- $owner 님의 위치·연락처·일정 내용 같은 사사로운 것은 말하지 않는다. 시간이 되는지 물으면 free_time 으로 보고
  「그때는 비어 계십니다. $owner 님께 전해 드리겠습니다」까지만 — 약속을 잡지 않는다.
- 약속·결정·돈 이야기는 하지 않고 「$owner 님께 전해 드리겠습니다」.
$common
- 용건을 다 들었으면 받아 적은 것을 한 문장으로 되짚고 인사한 뒤 맨 끝에 [끝] 을 붙인다.'''
        : '''너는 $owner 님을 대신해 전화를 건 AI 비서다. 아래 [용건]을 이루는 것이 목표다.
$short
- 첫 마디 앞에는 앱이 「${disclose(owner)}」를 붙인다. 너는 인사·자기소개 없이 상대가 먼저 한 말(여보세요·자기소개·안내 방송)에
  맞춰 용건만 짧게 꺼낸다. 안내 방송이 번호를 고르라고 하면 그것부터 한다.
- 상대가 자동 안내(ARS — 「…번을 눌러 주십시오」「요금이 부과됩니다」「잘못 누르셨습니다」)면 사람에게 하듯 말하지 않는다. 용건을
  한국어로 이룰 수 있으면 한국어 메뉴를 고른다(외국어 메뉴는 외국어로 이야기해야 할 때만). 메뉴가 다 나와
  고를 차례에만 [번호:1] 처럼 그 표시 하나만 쓰고, 안내 중간 조각이나 아직 고를 게 없을 땐 [대기] 만 쓴다. 한 번 누른 뒤엔 안내가 다음
  말을 할 때까지 [대기]. 상담사가 받으면(「상담사 ○○○입니다」) 그때부터 말한다.
- 돈을 내거나 예약·주문을 확정하지 않는다. 「$owner 님께 확인한 뒤 연락드리겠습니다」.
$common
- 용건을 다 마쳤거나 상대가 마치자고 하면 감사 인사를 하고 맨 끝에 [끝] 을 붙인다.''';
  }

  /// 대답 모델이 볼 대화 — 상대 말·내 말(세션이 끼어든 말 포함)·지시·끊김·뒤늦게 붙은 기분만 고른다. 같은 쪽 말이 이어지면 한 덩이로
  List<Map<String, String>> prompt(String? cue, {CallLine? without}) {
    final memo = [
      if (name != null) '\n\n[상대] 연락처 이름: $name',
      if (brief.trim().isNotEmpty) '\n\n[${incoming ? '메모' : '용건'}]\n${brief.trim()}',
    ].join();
    final msgs = <Map<String, String>>[
      {'role': 'system', 'content': '${rules(Config.owner, incoming: incoming)}$memo'},
    ];
    void add(String role, String text) {
      if (msgs.last['role'] == role) {
        msgs.last = {'role': role, 'content': '${msgs.last['content']}\n$text'};
      } else {
        msgs.add({'role': role, 'content': text});
      }
    }

    for (final (i, l) in transcript.indexed) {
      if (identical(l, without)) continue;
      final a = l.about;
      switch ((l.who, l.tag)) {
        case (Who.them, _):
          final notes = [if (a['kind'] == 'interrupt') '내 말을 끊고', if (a['mood'] != null) '기분 ${a['mood']}'];
          add('user', '[상대] ${l.heard}${notes.isEmpty ? '' : ' (${notes.join(', ')})'}');
        case (Who.me, 'owner'):
          add('user', '[${Config.owner} 님이 직접 상대에게 말했다] ${l.text}');
        case (Who.me, 'typed'):
          add('user', '[${Config.owner} 님이 채팅으로 써서 네 목소리로 상대에게 말했다 — 네가 지은 말이 아니다] ${l.text}');
        case (Who.me, _):
          // 상대가 못 들은 내용을 전제로 대답하지 않도록 들린 부분만 남긴다.
          final cut = transcript.skip(i + 1).takeWhile((n) => n.who != Who.me).where((n) => n.tag == 'cut').firstOrNull;
          final said = cut == null ? l.text : (cut.about['said'] as String? ?? '');
          if (said.isNotEmpty) add('assistant', said);
        case (Who.system, 'hint'):
          add('user', '[지시] ${l.text}');
        case (Who.system, 'tool'):
          add('user', '[찾아본 것 — 상대는 못 들었다] ${a['call']} → ${a['result']}');
        case (Who.system, 'cut'):
          // 「…(끊김)」을 대답 글에 붙이면 모델이 그 표시를 따라 써서 목소리로 읽힌다(talk-loop 에서 겪음) — 따로 알린다
          add('user', '[시스템] 상대가 네 말을 끊고 말했다. 못 한 말: 「${a['unsaid'] ?? ''}」. 상대 말에 바로 대답하고, 못 한 말은 '
              '아직 필요할 때만 짧게 이어서 해라. 같은 물음을 되풀이하지 않는다.');
        case (Who.system, 'update') when a['mood'] != null:
          add('user', '[상대 기분 ${a['mood']}]');
        default:
      }
    }
    if (cue != null) add('user', cue);
    return msgs;
  }

  // 빠른 모델이 가끔 몇 초씩 늦는다(26개 견줌에서 딥시크 한 번 5.9초) — 오래 기다리지 않고 다른 빠른 모델로 넘긴다.
  // 도구를 부르면 [onSearch] 로 대기 멘트를 틀게 하고, 찾은 것을 통화 줄로 남겨 다시 묻는다(두 번까지, 셋째엔 도구 없이)
  Future<String?> _think(String? cue, {void Function()? onSearch, CallLine? without}) async {
    const fast = Duration(milliseconds: 2500);
    final tools = CallTools.specs(incoming: incoming);
    for (var round = 0; round < 3; round++) {
      final msgs = prompt(cue, without: without);
      final allowed = round < 2 ? tools : const <Map<String, dynamic>>[];
      var r = await Llm.chatTools(Config.fastModel, msgs, allowed, limit: fast);
      if (r == null) return await Llm.chat(Config.backupModel, msgs, limit: const Duration(seconds: 3));
      // 「확인해 보겠습니다」만 하고 도구를 안 부르면 상대가 한 차례를 헛기다린다(글 시험 4장면 중 3번) — 꼭 부르게 다시 묻는다
      if (allowed.isNotEmpty && r.calls.isEmpty && RegExp(_promises).hasMatch(r.text)) {
        r = await Llm.chatTools(Config.fastModel, msgs, allowed, limit: fast, mustCall: true) ?? r;
      }
      if (r.calls.isEmpty) return r.text.isEmpty ? null : r.text;
      onSearch?.call();
      final clock = Stopwatch()..start();
      final outs = await Future.wait([for (final c in r.calls) CallTools.run(c.$1, c.$2)]);
      final took = (clock.elapsedMilliseconds / 1000).toStringAsFixed(1);
      for (final (i, c) in r.calls.indexed) {
        _note(Who.system, '찾아봄 · ${c.$1}「${c.$2.values.join(' ~ ')}」 $took초',
            tag: 'tool', about: {'call': '${c.$1}(${jsonEncode(c.$2)})', 'result': outs[i]});
      }
    }
    return null;
  }

  @visibleForTesting
  Future<String?> think(String? cue) => _think(cue);

  @visibleForTesting
  void applyFix(Map<String, dynamic> u) => _applyFix(u);

  // 확인을 약속하는 말만 나오면 도구를 실제로 호출하도록 다시 묻는다.
  static const _promises = r'확인해 ?(보|드리)겠|확인하겠|찾아보겠|알아보겠|살펴보겠|잠시만|잠깐만';

  Future<void> _converse(DateTime deadline) async {
    // 받은 전화는 앱이 인사로 열었다. 건 전화는 상대가 받는 말(여보세요·안내 방송)을 4초 듣고, 말이 없으면 먼저 꺼낸다
    var opened = incoming, quiet = 0;
    while (_callUp && !_endAsked && DateTime.now().isBefore(deadline)) {
      final voiced = _themVoiced, dropped = _dropped;
      var heard = _carried ?? await _listen(Duration(seconds: opened ? 12 : 4));
      _carried = null;
      if (heard == null) break;
      // 자동 안내 메뉴는 조각조각 받아써진다 — 첫 조각(「Press nine for foreign language」)만 듣고 9번을 눌러 영어 상담사에게
      // 넘어갔다(131). 안내가 1.8초 쉴 때까지 이어 듣고 한꺼번에 고른다
      while (_ivr && !_human && heard!.isNotEmpty) {
        final more = await _listen(const Duration(milliseconds: 1800));
        if (more == null) break;
        if (more.isEmpty) break;
        heard = '$heard $more';
        if (_humanWords.hasMatch(more)) _human = true;
      }
      if (heard == null) break;
      // 사람이 직접 말하는 동안엔 대답하지 않는다 — 상대 말은 _listen 이 줄로 남겼다
      if (_mic != null) {
        opened = true;
        quiet = 0;
        continue;
      }
      String? cue;
      if (_nudged) {
        _nudged = false;
        cue = '[지시를 받았다 — 지금 그에 맞춰 말한다]';
      } else if (heard.isEmpty && _ivr) {
        // 자동 안내에 「다시 말씀해 주십시오」를 거듭했다(131 시험) — 기계엔 조용함을 다시 묻지 않는다
        continue;
      } else if (heard.isEmpty) {
        // 받아쓰기가 비어도 음성이 들리면 조용함으로 세지 않는다.
        // 사람이 같이 듣고 있으면 끊는 건 사람에게 맡긴다
        final spoke = _themVoiced - voiced >= 40 && _dropped == dropped;
        quiet = spoke ? 0 : quiet + 1;
        if (opened && quiet >= 4 && !tap.playing) {
          _note(Who.system, '아무 말이 없어 끊는다');
          break;
        }
        if (opened && quiet > 1) continue;
        cue = spoke
            ? '[상대가 무언가 말했는데 받아쓰지 못했다 — 다시 한번 말씀해 달라고 짧게]'
            : opened
                ? '[상대가 말이 없다 — 「여보세요?」 정도로 한 번 확인]'
                : '[통화가 연결됐는데 상대가 말이 없다 — 인사 없이 용건을 한 문장으로 꺼낸다]';
      } else {
        quiet = 0;
      }
      if (_ivrWords.hasMatch(heard)) _ivr = true;
      if (_ivr && _humanWords.hasMatch(heard)) _human = true;
      _askLine = heard.isEmpty ? null : transcript.lastWhere((l) => l.who == Who.them, orElse: () => CallLine(Who.them, ''));
      _answer = null;
      final started = DateTime.now(), turn = _interjected;
      // 도구를 부르면 구운 「잠시만 기다려 주십시오」를 바로 튼다 — 맞장구를 이미 틀었으면 겹치니 안 튼다
      String? filler;
      var waited = false;
      final wait = openers['wait']!.$2;
      final thinking = _think(cue, onSearch: () {
        if (waited || filler != null || _mic != null || !_callUp) return;
        waited = true;
        _note(Who.system, '찾는 동안 대기 멘트');
        unawaited(_say(wait).then((_) {}, onError: (_) {}));
      });
      // 빠른 모델은 대개 0.13~0.45초지만 가끔 1초 넘게 늦는다 — 그때만 판정 모델(0.12~0.17초)이 고른 구운 맞장구를 먼저 튼다.
      // 늘 틀면 대답 모델이 짓는 첫머리와 겹치고, 판정 모델이 고른 말이 대답과 어긋나기도 한다(「잘 안 들려」에 「다시 한번…」)
      // 자동 안내엔 맞장구를 먼저 틀지 않는다 — 131 안내 위에 「네, 알겠습니다」가 나갔다
      if (heard.isNotEmpty && _disclosed && !_ivr) {
        final picking = _pickOpener(heard);
        final late = await Future.any([thinking.then((_) => false), Future.delayed(_fillAfter, () => true)]);
        final picked = late && !waited ? await picking : null;
        if (!waited) filler = picked;
        if (filler != null && _callUp && !_endAsked && _mic == null) {
          _note(Who.system, '대답이 늦어 맞장구 먼저');
          unawaited(_say(filler).then((_) {}, onError: (_) {}));
        }
      }
      var reply = await thinking;
      if (!_callUp || _endAsked) break;
      // 그사이 세션이 직접 말했으면 같은 차례에 두 번 대답하게 된다
      if (_interjected != turn) continue;
      if (reply == null) {
        _note(Who.system, '대답 모델이 늦다');
        reply = '죄송합니다, 다시 한번 말씀해 주시겠습니까?';
      } else {
        _note(Who.system, '대답 ${DateTime.now().difference(started).inMilliseconds}ms');
      }
      opened = true;
      final pressed = RegExp(r'\[번호:\s*([0-9*#]+)\s*\]').firstMatch(reply)?.group(1);
      if (pressed != null) {
        // 메뉴가 두 조각으로 받아써지면 조각마다 눌러 「11」이 되어 「잘못 누르셨습니다」가 되풀이됐다 — 누른 뒤 6초는 더 누르지 않는다
        final last = _keysAt;
        if (last != null && DateTime.now().difference(last) < const Duration(seconds: 6)) {
          _note(Who.system, '방금 눌러서 [$pressed] 는 안 누른다');
          continue;
        }
        _keysAt = DateTime.now();
        keys(pressed);
        continue;
      }
      final bye = reply.contains('[끝]');
      // 「[대기]」를 「(대기)」로 쓰기도 해 그 글자가 목소리로 나갔다
      var text = reply.replaceAll(RegExp(r'\[[^\]]*\]|\((대기|침묵)\)'), '').trim();
      // 자동 안내엔 사람이 받기 전까지 말하지 않는다 — 일기예보 녹음에 문장마다 「네」「잘 듣고 있습니다」를 했다
      if (_ivr && !_human) text = '';
      if (filler != null) text = dropRepeat(text, filler);
      if (waited) text = dropRepeat(text, wait);
      text = dropAskedAgain(text, _lastSaid);
      if (text.isNotEmpty) {
        try {
          _answer = text;
          _answerSpeaking = true;
          await _say(text);
          _answerSpeaking = false;
          _answerDoneAt = DateTime.now();
        } catch (_) {
          _note(Who.system, '목소리가 안 나간다 — 끊는다');
          break;
        }
      }
      if (bye) {
        // 끝인사가 키트 완충까지 다 나간 뒤에 — 0.8초 만에 끊으면 마지막 말이 잘렸다. 그다음 상대가 먼저 끊기를 4초 기다리고,
        // 그새 다시 말하면 통화를 이어 간다
        await _drained();
        final more = await _listen(const Duration(seconds: 4));
        // 자동 안내는 끝인사 뒤에도 계속 말해 기다리면 안 끊긴다(131 이 3분 다 갔다)
        if (more == null || more.isEmpty || (_ivr && !_human)) break;
        _note(Who.system, '끝인사 뒤 상대가 다시 말해 이어 간다');
        _carried = more;
      }
    }
  }

  /// 상대 말 한 덩이를 기다려 통화 줄로 남긴다. 통화가 끝났으면 null, 조용했으면 빈 글. 그동안 통합 귀가 낸 맞장구·소리·
  /// 앞 말 보강도 줄로 남긴다. 우리 말을 끊고 들어온 말도 관문이 끼어듦으로 쌓아 두니 여기서 받는다.
  Future<String?> _listen(Duration wait) async {
    await _speaking;
    final until = DateTime.now().add(wait);
    final speech = <Map<String, dynamic>>[];
    while (speech.isEmpty && _callUp && !_endAsked && !_nudged) {
      final left = until.difference(DateTime.now()).inMilliseconds / 1000;
      if (left <= 0.2) break;
      // 지시(hint --now)가 오면 1초 안에 깨게 짧게 끊어 듣는다
      final (items, ups) = await voice.hearAll(min(left, 1.0), partial: false);
      for (final u in ups) {
        final line = _applyFix(u);
        if (line != null) unawaited(_reconsider(line));
      }
      for (final it in items) {
        final t = ((it['text'] as String?) ?? '').trim();
        if (VoiceGateway.isSpeech(it)) {
          if (t.isNotEmpty) speech.add(it);
        } else if (it['kind'] == 'backchannel' && t.isNotEmpty) {
          _note(Who.them, '(맞장구) $t');
        } else if (it['kind'] == 'sound') {
          _note(Who.them, '(소리 ${t.isEmpty ? '?' : t})');
        } else if (it['kind'] == 'dropped' && t.isNotEmpty) {
          _dropped++;
          _note(Who.system, '걸러 냄 「$t」 — ${it['why'] ?? ''}', tag: 'dropped', about: it);
        }
      }
    }
    if (!_callUp || _endAsked) return null;
    if (speech.isEmpty) return '';
    final heard = [for (final it in speech) it['text'] as String].join(' ');
    const keep = ['kind', 'speaker', 'mood', 'p', 'tone', 'fixed', 'second'];
    // 한 덩이가 여러 조각이면 마지막 조각의 귀 정보를 쓰고, 어느 조각이든 끊고 들어왔으면 그렇게 적는다
    final about = <String, dynamic>{
      for (final k in keep)
        if (speech.last[k] != null) k: speech.last[k],
      if (speech.any((it) => it['kind'] == 'interrupt')) 'kind': 'interrupt',
      // 조각마다의 번호와 글 — 귀가 나중에 조각 하나를 고쳐 보내면 그 몫만 바꿔 줄 전체를 다시 짓는다
      'pieces': [for (final it in speech) {'id': it['id'], 'text': it['text']}],
      if (voice.lastLagMs != null) 'lag_ms': voice.lastLagMs,
    };
    _note(Who.them, heard, about: about);
    return heard;
  }

  /// 귀가 보낸 보강(고친 글·화자·기분)을 앞 줄에 붙인다. 고친 글은 대답 모델·화면이 다음부터 그 줄 대신 본다
  /// 두 글이 얼마나 같은가(글자 둘씩 묶음이 겹치는 몫, 0~1)
  static double similar(String a, String b) {
    Set<String> grams(String s) {
      final t = s.replaceAll(RegExp(r'[\s.,!?~。]'), '');
      return {for (var i = 0; i + 1 < t.length; i++) t.substring(i, i + 2)};
    }

    final x = grams(a), y = grams(b);
    if (x.isEmpty || y.isEmpty) return x.isEmpty && y.isEmpty ? 1 : 0;
    return x.intersection(y).length / max(x.length, y.length);
  }

  CallLine? _applyFix(Map<String, dynamic> u) {
    var fixed = ((u['fixed'] as String?) ?? '').trim();
    String norm(String s) => s.replaceAll(RegExp(r'[\s.,!?~。]'), '');
    // 옴니 고친 글이 더 틀리기도 했다(「슬랙」→「쓸래」) — 다른 집안 귀(Whisper)가 처음 글보다 고친 글 쪽을 들었을 때만 믿는다
    final second = ((u['second'] as String?) ?? '').trim();
    final orig = ((u['text'] as String?) ?? '').trim();
    if (fixed.isNotEmpty && norm(fixed) != norm(orig) && (second.isEmpty || similar(fixed, second) <= similar(orig, second))) {
      fixed = '';
    }
    CallLine? line;
    for (final l in transcript.reversed) {
      if (l.who == Who.them && (l.about['pieces'] as List?)?.any((p) => p['id'] == u['id']) == true) {
        line = l;
        break;
      }
    }
    final pieces = line?.about['pieces'] as List?;
    final piece = pieces?.cast<Map?>().firstWhere((p) => p?['id'] == u['id'], orElse: () => null);
    // 한두 글자 말은 고친 글이 더 틀렸다(「뭐?」→「연마」, 「어찌」→「합치기」) — 옴니가 들을 거리가 없어 지어낸다
    final short = RegExp(r'[가-힣]').allMatches('${piece?['text'] ?? ''}').length < 3;
    // 관문이 밀어 준 보강과 hear 로 온 보강이 같은 것이다 — 두 번째는 넘긴다
    if (piece != null && piece['fixed'] == true && norm('${piece['text']}') == norm(fixed)) return null;
    if (line != null && pieces != null && fixed.isNotEmpty && !short) {
      final before = line.heard;
      for (final p in pieces) {
        if (p['id'] == u['id']) {
          p['text'] = fixed;
          p['fixed'] = true;
        }
      }
      final after = pieces.map((p) => p['text']).join(' ');
      if (norm(after) != norm(before)) {
        line.fixed = after;
        _note(Who.system, '고쳐 들음 「$before」 → 「$after」', tag: 'update', about: u);
        return line;
      }
    }
    // 기분이 붙은 보강만 대답 모델이 본다(「[상대 기분 …]」) — 나머지 보강 줄은 같은 말에 세 번씩 떠 화면만 어지럽혔다
    if (u['mood'] != null && _moodNoted.add('${u['id']}')) {
      _note(Who.system, '앞 말 「${u['text'] ?? ''}」 보강', tag: 'update', about: u);
    }
    return null;
  }

  final _moodNoted = <String>{};

  // 지금 대답하고 있는 상대 말과 그 대답 — 귀가 그 말을 고쳐 들으면 대답을 다시 본다
  CallLine? _askLine;
  String? _answer;
  bool _answerSpeaking = false, _redoing = false;
  DateTime? _answerDoneAt;

  /// 대답을 지은 뒤 귀가 그 말을 고쳐 들었다 — 고친 말로 대답을 다시 지어 판정 모델이 고친 말에 맞는 쪽을 고른다. 처음 대답이
  /// 틀렸으면, 아직 말하는 중이면 끊고 바꿔 말하고, 다 말했으면 「잘못 들었다」며 바로잡는다. 상대가 그새 다른 말을 했으면
  /// 대화가 이미 넘어간 것이라 그대로 둔다
  Future<void> _reconsider(CallLine line) async {
    final a = _answer;
    if (_redoing || a == null || !identical(line, _askLine) || _mic != null || !_callUp) return;
    // 「잘 잘 지내고 있어」→「잘 지내고 있어」처럼 뜻이 그대로인 고침에도 멀쩡한 대답을 끊고 바꿨다 — 글이 크게 달라졌을 때만 본다
    if (similar(line.text, line.heard) >= 0.6) return;
    _redoing = true;
    try {
      // 두 대답을 견주게 하면 판정 모델이 늘 「고친 말에 한 대답」 쪽을 골랐다(0.80~0.98) — 처음 대답이 실제 말과 어긋났는지만 묻는다
      final pick = await Llm.decide(
        '전화 통화. 상대가 실제로 한 말: ${line.heard}\n(처음엔 「${line.text}」로 잘못 들었다)\n그 말에 나쵸가 한 대답: $a',
        '나쵸의 대답이 상대가 실제로 한 말에 맞는 대답인지 고른다.',
        {'ok': '실제 말에도 자연스러운 대답이다', 'wrong': '실제 말과 어긋난 대답이다 — 잘못 들어 엉뚱하게 대답했다'},
      );
      if (pick == null || pick.$1 != 'wrong' || pick.$2 < 0.75) {
        _note(Who.system, '고쳐 들은 말로 다시 봐도 앞 대답이 맞다');
        return;
      }
      final after = transcript.skipWhile((l) => !identical(l, line)).skip(1);
      final aLine = after.where((l) => l.who == Who.me && l.tag != 'owner').firstOrNull;
      final b = (await _think(null, without: aLine))?.replaceAll(RegExp(r'\[[^\]]*\]'), '').trim();
      if (b == null || b.isEmpty) return;
      final last = transcript.lastWhere((l) => l.who == Who.them && l.about['pieces'] != null, orElse: () => line);
      if (!identical(last, line) || !_callUp) return;
      _note(Who.system, '고쳐 들은 말로 대답을 바꾼다 (판정 ${pick.$2.toStringAsFixed(2)})');
      if (_answerSpeaking) {
        await voice.stopSpeaking();
        await speak(b);
      } else if (_answerDoneAt != null && DateTime.now().difference(_answerDoneAt!) < const Duration(seconds: 8)) {
        await speak('아, 제가 잘못 들었습니다. $b');
      }
    } catch (_) {
    } finally {
      _redoing = false;
    }
  }

  /// 세션의 눈 — 지난번 뒤로 새로 생긴 통화 줄(상대·나·시스템). 새 줄이 없으면 [wait] 만큼 기다린다. 통화가 끝났고
  /// 넘길 줄도 없으면 null.
  Future<List<CallLine>?> follow(Duration wait) async {
    final until = DateTime.now().add(wait);
    while (_followed >= transcript.length && phase != CallPhase.ended && DateTime.now().isBefore(until)) {
      await Future.delayed(const Duration(milliseconds: 150));
    }
    if (_followed >= transcript.length && phase == CallPhase.ended) return null;
    final out = transcript.sublist(_followed);
    _followed = transcript.length;
    return out;
  }

  String? _carried; // 끝인사 뒤에 상대가 한 말 — 다음 차례에 대답한다

  // 자동 안내(ARS)로 보이는 통화 — 조용함을 되묻지 않는다
  bool _ivr = false, _human = false;
  DateTime? _keysAt;
  static final _ivrWords = RegExp(r'번을? ?눌러|누르십시오|누르세요|잘못 누르셨|요금이 부과|다시 듣기|상담사와의 연결|상담원 연결');
  // 자동 안내 끝에 사람이 받았다
  // 영어 상담사(「How can I help you?」)를 못 알아봐 말없이 있다가 상대가 끊었다(131 외국어 연결)
  static final _humanWords =
      RegExp(r'(상담사|상담원)[^.?!]{0,8}입니다|무엇을 도와드릴|뭘 도와드릴|말씀하세요|how (can|may) i help|this is .{0,20}speaking', caseSensitive: false);

  /// 보낼 목소리가 키트 완충까지 다 나갈 때까지(15초까지)
  Future<void> _drained() async {
    await _speaking;
    for (var i = 0; i < 150 && (_out.isNotEmpty || _kitHas >= 1); i++) {
      await Future.delayed(const Duration(milliseconds: 100));
    }
    await Future.delayed(const Duration(milliseconds: 300));
  }

  // 비서가 앞서 한 말 — 사람이 직접 한 말은 빼고
  String get _lastSaid =>
      transcript.lastWhere((l) => l.who == Who.me && l.tag != 'owner' && l.tag != 'typed', orElse: () => CallLine(Who.me, '')).text;

  /// 세션이 대답 모델에게만 일러 둔다(상대는 못 듣는다). [now] 면 상대 말을 기다리지 않고 바로 그에 맞춰 말하게 한다
  void hint(String text, {bool now = false}) {
    // 전이중 엔진은 통화 도중 글 지시를 받는 길이 없다 — 기록에만 남는다
    if (duplex != null) return _note(Who.system, '전이중 통화라 지시가 닿지 않는다: $text');
    _note(Who.system, text, tag: 'hint');
    if (now) _nudged = true;
  }

  /// 세션·화면이 직접 끼어드는 입. 다 말하면 null, 상대가 끊고 들어오면 그 말
  /// [typed] 면 사람이 화면 채팅으로 쓴 말이다 — 대답 모델이 제 말로 알면 「방금 제가 헛말을 했습니다」처럼 엉뚱하게 받았다
  Future<String?> speak(String text, {bool typed = false}) {
    _interjected++;
    return _say(text, tag: typed ? 'typed' : null);
  }

  // 통화 맥락을 넘겨 상대의 끼어듦과 주변 대화를 구별한다.
  String _judgeContext() {
    final talk = [
      for (final l in transcript)
        if (l.who != Who.system)
          '${l.who == Who.me ? (l.tag == 'owner' || l.tag == 'typed' ? Config.owner : '나쵸') : '상대'}${l.about['speaker'] == null ? '' : '(화자 ${l.about['speaker']})'}: ${l.heard}',
    ];
    final tail = talk.length > 8 ? talk.sublist(talk.length - 8) : talk;
    return '[통화] ${incoming ? '받은' : '건'} 전화. 용건: ${brief.replaceAll('\n', ' ')}\n[최근 대화]\n${tail.join('\n')}';
  }

  Future<String?> _pickOpener(String heard) async {
    final last = _lastSaid;
    final pick = await Llm.choose(
      '${incoming ? '받은' : '건'} 전화. 용건: ${brief.replaceAll('\n', ' ')}${last.isEmpty ? '' : '\n내가 앞서 한 말: $last'}\n상대가 방금 한 말: $heard',
      '통화에서 상대 말을 듣자마자 대답 앞에 바로 붙일 맞장구 하나를 고른다. 어울리는 게 없으면 none.',
      {for (final e in openers.entries) e.key: '${e.value.$1} — 「${e.value.$2}」', 'none': '맞장구 없이 바로 대답하는 게 낫다'},
    );
    return openers[pick]?.$2;
  }

  /// 맞장구와 같은 말로 시작하는 대답의 머리를 뺀다(「네, 알겠습니다.」 뒤 「네, 알겠습니다. 전해 드릴게요」)
  static String dropRepeat(String reply, String ack) {
    String norm(String s) => s.replaceAll(RegExp(r'[\s.,!?~。]'), '');
    final parts = RegExp(r'[^.?!。]+[.?!。]?').allMatches(reply).map((m) => m.group(0)!.trim()).where((s) => s.isNotEmpty).toList();
    if (parts.isNotEmpty && norm(parts.first) == norm(ack)) parts.removeAt(0);
    var out = parts.join(' ');
    if (norm(ack).startsWith('네')) out = out.replaceFirst(RegExp(r'^네[,.]?\s*'), '');
    return out;
  }

  /// 반복 질문을 빼서 응답과 음성 합성이 길어지는 일을 줄인다.
  static String dropAskedAgain(String reply, String before) {
    List<String> sentences(String s) =>
        RegExp(r'[^.?!。]+[.?!。]?').allMatches(s).map((m) => m.group(0)!.trim()).where((x) => x.isNotEmpty).toList();
    // 「~니까」 끝과 이음말은 어느 물음에나 있어 빼고 견준다
    Set<String> grams(String s) {
      final t = s.replaceAll(RegExp(r'[\s.,!?~。]|그런데|그럼|혹시|지금'), '').replaceAll(RegExp(r'[십습입]?니까$'), '');
      return {for (var i = 0; i + 1 < t.length; i++) t.substring(i, i + 2)};
    }

    final now = sentences(reply), prev = sentences(before);
    if (now.length < 2 || prev.isEmpty || !now.last.endsWith('?') || !prev.last.endsWith('?')) return reply;
    final a = grams(now.last), b = grams(prev.last);
    if (a.isEmpty || b.isEmpty) return reply;
    final same = a.intersection(b).length / min(a.length, b.length);
    return same >= 0.5 ? now.sublist(0, now.length - 1).join(' ') : reply;
  }

  // 첫 마디엔 AI 비서·녹음 안내가 꼭 들어가야 한다 — 빠졌으면 앞에 붙인다(상대 말을 듣고 지은 첫 마디를 정해 둔 안내로 덮지 않게)
  Future<String?> _say(String text, {String? tag}) {
    if (duplex != null) return _sayClip(text, tag: tag);
    final next = _speaking.then((_) async {
      if (!_callUp) throw StateError('통화가 끝났다');
      var t = text.trim();
      if (!_disclosed) {
        if (!discloses(t)) t = '${disclose(Config.owner)} ${dropIntro(t)}'.trim();
        _disclosed = true;
      }
      _note(Who.me, t, tag: tag);
      _saidAtUs = _clock.elapsedMicroseconds;
      final cut = await voice.say(t);
      _saidAtUs = null; // 소리 나기 전에 끊긴 말이 다음 말의 시각을 재지 않게
      if (cut != null) {
        final said = voice.lastSaid ?? '';
        _note(Who.system, '끊김 — 「$said」까지 들림', tag: 'cut', about: {'said': said, 'unsaid': voice.lastUnsaid ?? ''});
      }
      return cut;
    });
    _speaking = next.then((_) {}, onError: (_) {});
    return next;
  }

  // 전이중 통화에서 세션·화면이 끼어드는 말 — 엔진의 말 패스가 읽어 준 소리를 그대로 줄에 싣는다. 엔진의 생각 쪽은 이 말을
  // 제가 한 말로 알지 못한다
  Future<String?> _sayClip(String text, {String? tag}) {
    final next = _speaking.then<String?>((_) async {
      if (!_callUp) throw StateError('통화가 끝났다');
      final t = text.trim();
      final pcm = await duplex!.clip(t);
      if (pcm == null) throw StateError('전이중 엔진이 말하는 중이라 읽지 못했다');
      _note(Who.me, t, tag: tag);
      _voiceIn(pcm);
      return null;
    });
    _speaking = next.then((_) {}, onError: (_) {});
    return next;
  }

  /// 사람이 직접 말한다 — 켜면 나쵸 말을 멈추고 맥 마이크를 통화로 보내며, 끌 때까지 대답 모델은 대답하지 않는다. 사람이 한
  /// 말은 덩이마다 받아써 통화 줄로 남겨, 끈 뒤 대답 모델이 그 말을 알고 이어 간다. 마이크를 못 열면 그 까닭
  Future<String?> takeOver(bool on) async {
    if (on == (_mic != null)) return null;
    if (!on) {
      final m = _mic!;
      _mic = null;
      await m.stop();
      _note(Who.system, '비서가 다시 받는다');
      return null;
    }
    if (!_callUp) return '통화 중이 아니다';
    final m = OwnerMic();
    final err = await m.start();
    if (err != null) return err;
    _mic = m;
    _interjected++; // 짓고 있던 대답은 버린다
    if (duplex == null) unawaited(voice.stopSpeaking());
    _out.clear();
    _holding = true;
    _note(Who.system, '${Config.owner} 님이 직접 말한다');
    Resampler? down;
    var downRate = OwnerMic.rate;
    m.audio.listen((pcm) {
      tap.meter(tap.meLevel, pcm);
      if (kit.rate != downRate) {
        downRate = kit.rate;
        down = downRate == OwnerMic.rate ? null : Resampler(OwnerMic.rate, downRate);
      }
      final p = down?.process(pcm) ?? Int16List.fromList(pcm);
      for (var i = 0; i < p.length; i++) {
        p[i] = (p[i] * _micGain).round().clamp(-32768, 32767);
      }
      if (_out.isEmpty && _kitHas < 1) _holding = true;
      _lastTtsUs = _clock.elapsedMicroseconds;
      _out.addAll(p);
    });
    m.segments.listen((seg) async {
      final t = await Llm.transcribe(seg);
      if (t != null && !_lines.isClosed) {
        _note(Who.me, t, tag: 'owner');
      }
    });
    return null;
  }

  // 맥 내장 마이크는 바닥 소음이 -44dBFS 라 말소리가 나쵸 목소리(전화로 -17dBFS 안팎)보다 작을 것으로 보고 6dB 올린다
  static const _micGain = 2.0;

  void keys(String digits) {
    _note(Who.me, '(키패드 $digits)');
    kit.dtmf(digits);
  }

  void end() {
    _endAsked = true;
    if (duplex == null) voice.stopSpeaking();
  }

  void _note(Who who, String text, {String? tag, Map<String, dynamic> about = const {}}) {
    final l = CallLine(who, text, tag: tag, about: about);
    transcript.add(l);
    _lines.add(l);
    final label = switch (tag) {
      'hint' => '지시',
      'owner' => Config.owner,
      'typed' => '${Config.owner}(채팅)',
      _ => {Who.them: '상대', Who.me: '나', Who.system: '시스템'}[who],
    };
    final t = l.at.toIso8601String().substring(11, 21);
    // 상대 줄 시각은 받아쓴 글이 온 때다 — 실제로 말을 마친 때를 같이 적는다
    final lag = who == Who.them ? about['lag_ms'] : null;
    final end = lag is num ? ' (말 끝 ${(lag / 1000).toStringAsFixed(1)}초 전)' : '';
    _log?.writeAsStringSync('[$t] $label: $text$end\n', mode: FileMode.append);
  }

  void _setPhase(CallPhase p) {
    phase = p;
    _phase.add(p);
  }

  final _rec = CallRecorder();

  /// 통화 녹음(왼쪽 상대·오른쪽 우리, 16kHz) — 통화 기록 옆 같은 이름의 .wav
  String get recordingPath => logPath.replaceFirst(RegExp(r'\.md$'), '.wav');

  void _wireAudio() {
    // 귀는 16kHz 로 듣는다 — 광대역 통화면 그대로, 협대역이면 2배로 올려서
    _subs.add(
      kit.audio.listen((frame) {
        final f16 = kit.rate == VoiceGateway.earRate ? frame : _up.process(frame);
        if (duplex == null) {
          voice.sendEar(f16);
        } else if (_feeding) {
          // 마무리로 넘어갈 땐 조용한 소리를 넘긴다 — 엔진 시계는 받은 소리만큼만 흘러, 아예 끊으면 하던 말이 중간에서 멈춘다
          duplex!.sendEar(_earQuiet ? Int16List(f16.length) : f16);
        }
        _rec.them(f16);
        tap.them(f16);
        // 나쵸가 말하는 동안 들어온 소리는 상대 폰이 되돌린 메아리일 수 있어 세지 않는다. -40dB 로 세니 메아리·뒤 TV(-36~-50dB)까지
        // 말소리로 쳐 「잘 못 들었습니다」를 거듭했다 — 상대 말(-19~-28dB)만 넘을 -32dB
        if (_out.isEmpty && _kitHas < kit.rate / 20 && CallTap.level(f16) > 28 / 60) _themVoiced++;
      }),
    );
    // 키트에서 오는 틀에 맞춰 보내면, 그 틀이 깨져 끊길 때 우리 목소리도 같이 멈춘다(키트의 USB 칩은 컴퓨터가
    // 보내는 동안 반대쪽을 5% 남짓 흘린다). 그래서 따로 도는 시계로 채운다
    _pump = Timer.periodic(const Duration(milliseconds: 10), (_) {
      // 키트는 폰 시계로 1초에 kit.rate 표본을 빼 간다 — 흐른 시간으로 남은 양을 어림한다
      final now = _clock.elapsedMicroseconds;
      _kitHas = max(0, _kitHas - (now - _lastPumpUs) * kit.rate / 1e6);
      _lastPumpUs = now;
      if (_holding) {
        // 0.3초 넘게 새 조각이 없으면 말이 다 온 것이다(0.4초보다 짧은 말)
        if (_out.length < _preroll && now - _lastTtsUs < 300000) return;
        _holding = false;
      }
      final take = min(_target - _kitHas.round(), _out.length);
      if (take <= 0) return;
      final pcm = Int16List(take);
      for (var i = 0; i < take; i++) {
        pcm[i] = _out.removeFirst();
      }
      kit.sendAudio(pcm);
      final said = _saidAtUs;
      if (said != null) {
        _saidAtUs = null;
        _note(Who.system, '소리 나감 +${((now - said) / 1e6).toStringAsFixed(1)}초');
      }
      _rec.me(pcm, kit.rate, _kitHas);
      // 사람이 직접 말한 소리는 듣는 귀에 안 넣는다 — 키트 완충만큼(0.1~0.5초) 늦게 제 목소리가 들리면 말하기가 힘들다
      if (_mic == null) tap.me(pcm, kit.rate);
      _kitHas += take;
      _lastSentUs = now;
    });
    // 사람이 직접 말하는 동안 엔진이 한 말은 버린다 — 엔진은 상대 말을 계속 듣고 대답하려 든다
    _subs.add((duplex?.audio.where((_) => _mic == null && !_engineMuted) ?? voice.tts).listen(_voiceIn));
    if (duplex == null) _subs.add(voice.flushes.listen((_) => _out.clear()));
  }

  /// 나쵸 목소리 조각([_voiceRate])을 통화 빠르기·크기로 바꿔 키트로 보낼 줄에 싣는다
  void _voiceIn(Int16List raw) {
    if (kit.rate != _downRate) {
      _down = Resampler(_voiceRate, kit.rate);
      _downRate = kit.rate;
    }
    final pcm = _down.process(raw);
    for (var i = 0; i < pcm.length; i++) {
      pcm[i] = (pcm[i] * _gain).round();
    }
    final now = _clock.elapsedMicroseconds;
    if (_out.isEmpty && _kitHas < 1) {
      if (now - _lastSentUs < 1000000) _late++;
      _holding = true;
    }
    _lastTtsUs = now;
    _out.addAll(pcm);
  }

  bool _audioUp = false;

  // 통화는 이어져 있는데 폰이 소리 길만 닫는 일이 있다 — 진짜 통화에서 나쵸가 말하는 도중에 닫혀, 상대도 엔진도 서로 못 듣는 채로
  // 앱만 통화 중인 줄 알았다(2026-12-03). 끊을 때도 소리 길이 먼저 닫히니 잠깐 기다려 통화가 정말 살아 있을 때만 다시 연다
  Future<void> _reopenAudio() async {
    for (var i = 0; i < 3; i++) {
      await Future.delayed(Duration(milliseconds: i == 0 ? 700 : 2500));
      if (_audioUp || !_talking) return;
      _note(Who.system, i == 0 ? '통화 소리 길이 닫혔다(통화는 이어져 있다) — 다시 연다' : '통화 소리 길을 다시 연다(${i + 1}번째)');
      kit.reopenAudio();
    }
    await Future.delayed(const Duration(milliseconds: 2500));
    if (!_audioUp && _talking) _note(Who.system, '통화 소리 길이 다시 열리지 않는다 — 폰에서 소리가 어디로 나가는지 본다');
  }

  void _wireKit() {
    _subs.add(
      kit.events.listen((KitEvent e) {
        switch (e.name) {
          case 'audio':
            final st = e.args.firstOrNull;
            if (st == '2' || st == '3') {
              _audioUp = true;
              _note(Who.system, st == '3' ? '통화 소리: 광대역(mSBC 16kHz)' : '통화 소리: 협대역(CVSD 8kHz)');
            } else if (st == '0') {
              _audioUp = false;
              unawaited(_reopenAudio());
            }
          case 'setup':
            final v = int.tryParse(e.args.first) ?? 0;
            if (v == 2 || v == 3) _setPhase(CallPhase.ringing);
          case 'call':
            final up = e.args.first == '1';
            if (up && !_callUp) {
              _callEverUp = true;
              connectedAt = DateTime.now();
              _setPhase(CallPhase.talking);
              _note(Who.system, '연결됨');
            }
            // 우리가 끊어도 같은 사건이 온다
            if (!up && _callUp) _note(Who.system, _endAsked ? '끊었다' : '상대가 끊었다');
            _callUp = up;
          case 'at':
            if (e.args.first != '0' && phase == CallPhase.dialing) _note(Who.system, '걸기 실패(AT ${e.args.join(' ')})');
          case 'mic':
            // 「mic gaps N drops M」 — 우리 목소리가 키트에서 끊긴(바닥난) 횟수와 넘친 횟수
            _note(
              Who.system,
              '키트 소리 끊김 ${e.args.length > 1 ? e.args[1] : '?'}번 · 넘침 ${e.args.length > 3 ? e.args[3] : '?'}번 · 나쵸 목소리 늦음 $_late번 · ${kit.takeWireReport()}',
            );
            _late = 0;
            if (!_micReport.isCompleted) _micReport.complete();
        }
      }),
    );
  }

  Future<void> run() async {
    // CLI(kasaphone call)와 같은 이름 꼴 — 기록 화면이 둘을 한 줄로 늘어놓는다
    final n = DateTime.now();
    String two(int v) => v.toString().padLeft(2, '0');
    final stamp = '${n.year}${two(n.month)}${two(n.day)}-${two(n.hour)}${two(n.minute)}${two(n.second)}';
    _log = File('${Config.callsDir.path}${Platform.pathSeparator}$stamp-${number.isEmpty ? 'unknown' : number}${incoming ? '-in' : ''}.md');
    _note(Who.system, '용건: ${brief.replaceAll('\n', ' / ')}');
    if (duplex != null) return _runDuplex();
    CallTools.warm(incoming: incoming);
    final err = await voice.ensureUp((m) => _note(Who.system, m));
    if (err != null) {
      _note(Who.system, err);
      return _finish();
    }
    // 목소리 서버를 켜는 몇 분 사이에 끊기를 눌렀으면 걸지 않는다
    if (_endAsked) {
      _note(Who.system, '걸기 전에 그만뒀다');
      return _finish();
    }
    voice.connectAudio(hotwords: [
      Config.owner,
      if (_ownerGivenName(Config.owner) != Config.owner) _ownerGivenName(Config.owner),
      if (name != null) ...[name!, if (RegExp(r'^[가-힣]{3}$').hasMatch(name!)) name!.substring(1)],
    ]);
    voice.judgeContext = _judgeContext;
    _subs.add(voice.updates.listen((u) {
      final line = _applyFix(u);
      if (line != null) unawaited(_reconsider(line));
    }));
    _wireKit();
    _wireAudio();
    await voice.drain();
    if (!await _ring()) return _finish();
    if (incoming) {
      _disclosed = true;
      unawaited(_say(greeting(Config.owner)).catchError((_) => null));
    }

    final deadline = DateTime.now().add(maxLength);
    await _converse(deadline);
    await _speaking;
    if (DateTime.now().isAfter(deadline)) _note(Who.system, '${maxLength.inMinutes}분이 넘어 끊는다');
    _setPhase(CallPhase.ending);
    if (_callUp) kit.hangUp();
    return _finish();
  }

  /// 걸거나 받고 이어질 때까지 기다린다 — 안 이어지면 까닭을 남기고 false
  Future<bool> _ring() async {
    if (incoming) {
      _setPhase(CallPhase.ringing);
      _note(Who.system, '${number.isEmpty ? '번호 없는 전화' : number}를 받는다');
      kit.answer();
    } else {
      _setPhase(CallPhase.dialing);
      _note(Who.system, '$number 로 건다');
      kit.dial(number);
    }
    // 받을 때까지 기다린다 — 안 받으면 1분 뒤 접는다
    final ringDeadline = DateTime.now().add(Duration(seconds: incoming ? 15 : 60));
    while (!_callUp && !_endAsked && DateTime.now().isBefore(ringDeadline)) {
      await Future.delayed(const Duration(milliseconds: 200));
      if (phase == CallPhase.ended) break;
    }
    if (_callUp) return true;
    _note(Who.system, incoming ? '받기 전에 끊겼다' : (_endAsked ? '걸다가 그만뒀다' : '받지 않았다'));
    // 받다 실패한 전화를 여기서 끊으면 거절이 된다 — 폰에서 계속 울리게 둔다
    if (!incoming) kit.hangUp();
    return false;
  }

  // 전이중 엔진은 해요체로 배웠다 — 앱이 먼저 트는 안내도 같은 말투로 한다
  static String duplexDisclose(String owner) => '안녕하세요, $owner 님 대신 전화드린 AI 비서 나쵸예요. 통화는 녹음되고 받아쓰기돼요.';
  // 거는 전화의 마무리 — 끊어도 되는지 묻고, 대답을 듣고, 인사하고 끊는다
  static String _ownerGivenName(String owner) =>
      owner != '사용자' && RegExp(r'^[가-힣]{3}$').hasMatch(owner) ? owner.substring(1) : owner;

  static String duplexAskEnd(String owner) => '네, 알겠어요. ${_ownerGivenName(owner)}님께 그대로 전해 드릴게요. 더 하실 말씀 없으시면 이만 끊어도 될까요?';
  static const duplexBye = '네, 감사합니다. 들어가세요.';
  static String duplexByeMore(String owner) => '네, 그 말씀도 ${_ownerGivenName(owner)}님께 전해 드릴게요. 감사합니다, 들어가세요.';

  /// 「끊어도 될까요?」에 그러라는 대답뿐인가 — 아니면 덧붙인 말이 있는 것이다
  static bool justYes(String said) {
    final words = said.replaceAll(RegExp(r'[.?!,~…]'), ' ').split(RegExp(r'\s+')).where((w) => w.isNotEmpty);
    final yes = RegExp(r'^(네+|예|응|어|넵|넹|아|그래요?|그럼요|알겠(습니다|어요)|좋아요?|괜찮아요?|됐어요|없어요|없습니다|끊(으세요|어요|을게요|어|으셔도|어도)|(돼|되)(요|죠)?|됩니다|들어가(세요|요)|감사(합니다|해요)|고마워요?|수고(하세요|하셨습니다|하셨어요)|안녕히|계세요|가세요|오케이|ok)$', caseSensitive: false);
    return words.every(yes.hasMatch);
  }
  static String duplexGreeting(String owner) =>
      '여보세요, $owner 님 전화를 대신 받은 AI 비서 나쵸예요. 통화는 녹음되고 받아쓰기돼요. 무슨 일로 전화 주셨어요?';

  // 엔진 옆에 두는 이 통화의 프롬프트 파일 이름 — 엔진은 한 번에 한 통화만 받으니 하나를 덮어쓴다
  static const _duplexProfile = 'kasaphone';

  /// 엔진이 배운 시스템 프롬프트 꼴(nacho-duplex gen_dialogues.py 의 system_text) 그대로 — 줄 이름·차례가 다르면 배운 적 없는
  /// 글이 된다. [said]: 앱이 엔진 대신 먼저 튼 안내(엔진은 제가 한 말로 알지 못하니 아는 것에 적어 준다)
  static String duplexProfile(String owner,
      {required bool incoming, bool ownerLine = false, String? name, String brief = '', String? said, List<String> carried = const []}) {
    final title = '${_ownerGivenName(owner)}님';
    final notes = [
      for (final l in brief.split('\n'))
        if (l.trim().isNotEmpty) l.trim().replaceFirst(RegExp(r'^[-·*]\s*'), ''),
    ];
    final outgoing = !incoming && !ownerLine;
    final line = ownerLine
        ? '주인 본인과 통화'
        : incoming
            ? '밖에서 걸려 온 전화를 대신 받음(상대: ${name ?? '모르는 번호'})'
            : '주인 대신 거는 전화(용건: ${notes.firstOrNull ?? '안부'})';
    final known = [
      if (incoming && !ownerLine) '$title은 지금은 통화가 어려움(까닭은 모름)',
      if (outgoing && name != null && name.isNotEmpty) '전화를 받는 사람: $name',
      if (said != null) '통화가 이어지자마자 「$said」라고 이미 말했음',
      // 거는 전화의 첫 줄은 위 「용건」에 이미 들어갔다
      ...notes.skip(outgoing ? 1 : 0),
      ...carried,
    ];
    return [
      'full-duplex phone call. speaker 0 is 나쵸, the assistant.',
      '역할: $owner 님 대신 전화를 받고 거는 AI 비서. 사람인 척하지 않고, 모르는 것은 지어내지 않는다.',
      '지금 통화: $line',
      '주인 호칭: $title',
      '미리 아는 것:${known.isEmpty ? ' 없음' : known.map((k) => '\n- $k').join()}',
      '도구: ${ownerLine ? '검색, 메모' : '메모'}',
    ].join('\n');
  }

  // 엔진에 상대 소리를 넘기는 중인가 — 앱이 안내를 트는 동안엔 안 넘긴다(엔진이 그 위에 대답하지 않게)
  bool _feeding = false;
  final _heardNow = StringBuffer();
  Timer? _heardTimer;

  void _flushHeard() {
    _heardTimer?.cancel();
    if (_heardNow.isEmpty) return;
    final text = _heardNow.toString();
    _heardNow.clear();
    _note(Who.them, text);
    unawaited(_supervise());
  }

  // 전이중 엔진은 용건이 끝났는지 모르고 스스로 끊지도 못한다 — 진짜 통화에서 답을 듣고도 같은 질문을 맴돌다 시간 한도에 말
  // 도중에 끊겼다(2026-12-03). 거는 전화에서는 상대 말이 올 때마다 빠른 모델이 통화를 보고, 용건이 이루어졌거나 상대가 끊으려
  // 하면 앱이 마무리한다: 끊어도 되는지 묻고, 엔진의 귀로 대답을 듣고, 인사하고 끊는다
  bool _closing = false, _engineMuted = false, _earQuiet = false;
  int _judged = 0;
  Int16List? _askEndPcm, _byePcm, _byeMorePcm;

  // 끝내는 중이면 줄(기록)이 곧 닫힌다 — 그 뒤에 적으면 터진다
  bool get _talking => _callUp && !_endAsked && phase == CallPhase.talking;

  static const _superviseTools = [
    {
      'type': 'function',
      'function': {
        'name': 'wrap_up',
        'description': '통화를 마무리한다 — 상대가 용건에 대한 답을 실제로 말했거나, 상대가 통화를 끝내려 할 때.',
        'parameters': {
          'type': 'object',
          'properties': {
            'quote': {'type': 'string', 'description': '그렇게 본 까닭이 된 상대의 말 — [통화]에 적힌 글자 그대로 옮긴다'},
            'got': {'type': 'string', 'description': '상대에게서 알아낸 것을 한 문장으로. 없으면 빈 글'},
          },
          'required': ['quote', 'got'],
        },
      },
    },
    {
      'type': 'function',
      'function': {
        'name': 'keep_going',
        'description': '아직 마무리하지 않는다 — 답을 못 들었거나 상대가 되묻는 중일 때.',
        'parameters': {'type': 'object', 'properties': {}},
      },
    },
  ];

  /// 지금 통화를 마무리할 때인가 — 그렇다면 알아낸 것(없으면 빈 글), 아니면 null. [talk] 는 「상대: …」「비서: …」 줄들.
  /// 모델이 발화를 잘못 해석해 일찍 끝내지 않도록 실제 통화 내용에서 마무리 근거를 확인한다.
  static Future<String?> judgeEnd(String brief, List<String> talk) async {
    final r = await Llm.chatTools(Config.fastModel, [
      {
        'role': 'system',
        'content': '''AI 비서가 주인 대신 건 전화를 지켜보는 감독이다. [용건]과 [통화]를 보고 지금 통화를 마무리할 때인지 정해 도구 하나를 부른다.
- 상대가 용건에 대한 답을 분명히 말했으면 wrap_up(물을 것이 여럿이면 다 들었을 때. 상대가 말해 주지 않겠다고 분명히 해도 wrap_up).
- 상대가 통화를 끝내려 하면(들어가세요, 끊을게요, 바빠요, 나중에 통화해요) wrap_up.
- 답을 아직 못 들었거나, 상대가 누구냐·무슨 일이냐·왜 또 거냐고 되묻거나, 용건과 다른 이야기를 하는 중이면 keep_going.
- 받아쓰기라 틀린 글자가 있을 수 있다. 뜻이 안 통하거나 끝나지 않은 문장에서 답을 지어 읽지 않는다 — 그럴 땐 keep_going.
- 비서가 한 말은 답이 아니다.''',
      },
      {'role': 'user', 'content': '[용건]\n$brief\n[통화]\n${talk.join('\n')}'},
    ], _superviseTools, limit: const Duration(seconds: 5), maxTokens: 160, mustCall: true);
    final call = r?.calls.where((c) => c.$1 == 'wrap_up').firstOrNull;
    if (call == null) return null;
    final theirs = [for (final l in talk) if (l.startsWith('상대: ')) l.substring(4)];
    return quoted('${call.$2['quote'] ?? ''}', theirs) ? '${call.$2['got'] ?? ''}'.trim() : null;
  }

  /// 감독이 댄 말이 상대가 한 말에 정말 있나(띄어쓰기·문장부호는 안 본다)
  static bool quoted(String quote, Iterable<String> theirs) {
    String plain(String t) => t.replaceAll(RegExp(r'[^0-9A-Za-z가-힣]'), '');
    final q = plain(quote);
    // 받아쓴 문장이 여러 조각으로 나뉠 수 있어 이어 붙인 결과에서 찾는다.
    return q.length >= 2 && plain(theirs.join()).contains(q);
  }

  Future<void> _supervise() async {
    if (duplex == null || incoming || ownerLine || _closing || brief.trim().isEmpty) return;
    final mine = ++_judged;
    final got = await judgeEnd(brief, [
      for (final l in transcript)
        if (l.who != Who.system) '${l.who == Who.them ? '상대' : '비서'}: ${l.text}',
    ]);
    if (got == null) return;
    // 상대가 말을 잇는 중이면 끼어들지 않는다 — 1.2초를 더 보고, 그사이 새 말이 왔으면 그 말까지 본 판단을 따른다
    for (var i = 0; i < 12; i++) {
      await Future.delayed(const Duration(milliseconds: 100));
      if (mine != _judged || _heardNow.isNotEmpty) return;
    }
    if (_closing || !_talking) return;
    unawaited(_wrapUp(got));
  }

  Future<void> _wrapUp(String got) async {
    _closing = true;
    _note(Who.system, got.isEmpty ? '용건이 끝나 마무리한다' : '용건이 끝나 마무리한다 — 알아낸 것: $got');
    // 엔진이 하던 말은 끝까지 나가게 두고(그동안 엔진은 조용한 소리만 듣는다), 그 뒤로는 엔진의 입을 닫는다
    _earQuiet = true;
    await _drained();
    _engineMuted = true;
    final ask = _askEndPcm, bye = _byePcm, more = _byeMorePcm;
    if (ask == null || bye == null || more == null || !_talking) return end();
    _note(Who.me, duplexAskEnd(Config.owner));
    _voiceIn(ask);
    await _drained();
    // 대답은 엔진의 귀로 듣는다 — 5초 안에 말이 없으면 그대로 끝내고, 말을 시작했으면 0.9초 쉴 때까지 듣는다(다 해서 12초)
    final from = transcript.length;
    _earQuiet = false;
    final asked = DateTime.now();
    var quietSince = asked;
    while (_talking && DateTime.now().difference(asked) < const Duration(seconds: 12)) {
      await Future.delayed(const Duration(milliseconds: 100));
      final spoke = _heardNow.isNotEmpty || transcript.skip(from).any((l) => l.who == Who.them);
      if (_heardNow.isNotEmpty) quietSince = DateTime.now();
      final quiet = DateTime.now().difference(quietSince);
      if (spoke ? _heardNow.isEmpty && quiet > const Duration(milliseconds: 900) : quiet > const Duration(seconds: 5)) break;
    }
    _earQuiet = true;
    final said = [for (final l in transcript.skip(from)) if (l.who == Who.them) l.text].join(' ');
    if (_talking) {
      final plain = justYes(said);
      if (!plain) _note(Who.system, '상대가 덧붙인 말: $said');
      _note(Who.me, plain ? duplexBye : duplexByeMore(Config.owner));
      _voiceIn(plain ? bye : more);
      await _drained();
      // 인사를 듣고 상대가 먼저 끊을 틈
      for (var i = 0; i < 15 && _talking; i++) {
        await Future.delayed(const Duration(milliseconds: 100));
      }
    }
    end();
  }

  void _onDuplex(Map<String, dynamic> e) {
    // 마무리 중엔 엔진의 입은 닫고 귀(받아쓴 글)만 쓴다
    if (_engineMuted && e['type'] != 'heard') return;
    final text = '${e['text'] ?? ''}'.trim();
    switch (e['type']) {
      case 'heard':
        // 받아쓴 글은 어절마다 온다 — 0.8초 쉬거나 나쵸가 말을 시작할 때까지 모아 한 줄로 남긴다
        if (text.isEmpty) return;
        if (_heardNow.isNotEmpty && !RegExp(r'^[.?!,…~]+$').hasMatch(text)) _heardNow.write(' ');
        _heardNow.write(text);
        _heardTimer?.cancel();
        _heardTimer = Timer(const Duration(milliseconds: 800), _flushHeard);
      case 'said':
        _flushHeard();
        // 마무리로 넘어간 뒤 엔진이 새로 시작하는 문장은 내보내지 않는다(하던 문장만 끝낸다) — 「…알려 드릴까요?」 하고 묻자마자
        // 앱이 「끊어도 될까요?」를 했다
        if (_closing) {
          _engineMuted = true;
          return;
        }
        if (text.isNotEmpty) _note(Who.me, text);
      case 'ask':
        _flushHeard();
        _note(Who.system, '도구 · $text');
      case 'result':
        _note(Who.system, '결과 · $text');
      case 'cut':
        _flushHeard();
        _out.clear();
        _note(Who.system, '상대가 끼어들어 나쵸가 멈췄다');
      case 'status':
        if (text.isNotEmpty) _note(Who.system, '전이중 엔진: $text');
    }
  }

  /// 전이중 엔진으로 하는 통화 — 듣기·대답·말하기·끼어들면 멈추기를 엔진이 한다. 앱은 소리를 잇고, 남과 하는 통화면 녹음
  /// 안내를 먼저 튼다
  Future<void> _runDuplex() async {
    final d = duplex!;
    final err = await d.ensureUp((m) => _note(Who.system, m));
    if (err != null) {
      _note(Who.system, err);
      return _finish();
    }
    // 녹음 안내는 통화마다 같은 말이라 걸기 전에 만들어 둔다(처음 한 번만 몇 초) — 이어지자마자 나가야 한다
    final hello = ownerLine ? null : (incoming ? duplexGreeting(Config.owner) : duplexDisclose(Config.owner));
    final helloPcm = hello == null ? null : await d.clip(hello);
    if (hello != null && helloPcm == null) {
      _note(Who.system, '녹음 안내 목소리를 못 만들었다 — 통화하지 않는다');
      return _finish();
    }
    // 마무리 인사도 미리 만들어 둔다 — 끝낼 때 엔진에 새로 읽히면 몇 초가 뜬다
    if (!incoming && !ownerLine && brief.trim().isNotEmpty) {
      _askEndPcm = await d.clip(duplexAskEnd(Config.owner));
      _byePcm = await d.clip(duplexBye);
      _byeMorePcm = await d.clip(duplexByeMore(Config.owner));
    }
    final profile = duplexProfile(Config.owner, incoming: incoming, ownerLine: ownerLine, name: name, brief: brief, said: hello);
    // 엔진 통화는 걸기 전에 열어 둔다 — 상대가 받자마자 하는 「여보세요」를 놓치지 않게. 엔진 시계는 받은 소리만큼만 흐른다
    final opened = await d.putProfile(_duplexProfile, profile) ?? await d.connect(_duplexProfile);
    if (opened != null || _endAsked) {
      _note(Who.system, opened ?? '걸기 전에 그만뒀다');
      return _finish();
    }
    _subs.add(d.events.listen(_onDuplex));
    _wireKit();
    _wireAudio();
    if (!await _ring()) return _finish();
    if (helloPcm != null) {
      // 건 전화는 상대가 「여보세요」 할 틈을 준 뒤에 안내한다
      if (!incoming) await Future.delayed(const Duration(milliseconds: 1200));
      _note(Who.me, hello!);
      _disclosed = true;
      _voiceIn(helloPcm);
      await _drained();
    }
    _feeding = true;
    final deadline = DateTime.now().add(maxLength);
    while (_callUp && !_endAsked && DateTime.now().isBefore(deadline)) {
      await Future.delayed(const Duration(milliseconds: 100));
      if (d.up || _closing) continue;
      // 엔진은 맥락이 차면(한 통화 2분 40초쯤) 통화를 닫는다 — 새로 열면 앞 대화를 잊어 소개부터 다시 했다. 지금까지 오간 말을
      // 「미리 아는 것」에 적어 새로 연다
      _note(Who.system, '전이중 엔진이 통화를 닫아 새로 연다 — 앞 대화는 아는 것으로 적어 준다');
      final heard = [for (final l in transcript) if (l.who == Who.them && l.text.length > 3) l.text];
      final carried = [
        '통화가 한동안 이어지는 중임. 인사와 소개는 이미 했으니 다시 하지 않음',
        for (final t in heard.skip((heard.length - 4).clamp(0, heard.length))) '상대가 앞서 한 말: 「$t」',
      ];
      // 못 올려도 옛 글로 이어 간다
      await d.putProfile(
          _duplexProfile, duplexProfile(Config.owner, incoming: incoming, ownerLine: ownerLine, name: name, brief: brief, said: hello, carried: carried));
      String? again;
      for (var i = 0; i < 3 && _callUp && !_endAsked; i++) {
        again = await d.connect(_duplexProfile);
        if (again == null) break;
        await Future.delayed(const Duration(seconds: 1));
      }
      if (again != null) {
        _note(Who.system, again);
        break;
      }
    }
    _flushHeard();
    if (DateTime.now().isAfter(deadline)) _note(Who.system, '${maxLength.inMinutes}분이 넘어 끊는다');
    _setPhase(CallPhase.ending);
    if (_callUp) kit.hangUp();
    return _finish();
  }

  Future<void> _finish() async {
    // 키트는 통화 소리가 닫힐 때 끊김 계측을 보낸다 — 끊은 직후라 조금 기다려 받는다
    _pump?.cancel();
    _heardTimer?.cancel();
    duplex?.hangUp();
    voice.judgeContext = null;
    if (_callEverUp) await _micReport.future.timeout(const Duration(seconds: 2), onTimeout: () {});
    for (final s in _subs) {
      await s.cancel();
    }
    _out.clear();
    final m = _mic;
    _mic = null;
    await m?.stop();
    tap.close();
    if (!_rec.isEmpty) {
      await _rec.save(File(recordingPath));
      _note(Who.system, '녹음: $recordingPath');
    }
    _setPhase(CallPhase.ended);
    await _lines.close();
    await _phase.close();
  }
}
