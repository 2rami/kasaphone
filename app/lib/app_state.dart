import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:flutter_libserialport/flutter_libserialport.dart';

import 'agent/assistant.dart';
import 'agent/call_session.dart';
import 'calls/call_log.dart';
import 'contacts/contacts.dart';
import 'config.dart';
import 'kit/kit.dart';
import 'kit/link.dart';
import 'sms/sms.dart';
import 'voice/call_tap.dart';
import 'voice/duplex.dart';
import 'voice/gateway.dart';

/// 키트 상태 — 사건 줄로 받은 것을 사람이 읽을 말로
class KitStatus {
  String? port, phone, phoneName, operator;
  int conn = 0, signal = -1, battery = -1, setup = 0;
  bool call = false, pairing = false;
  String? incoming; // 걸려 오는 번호

  /// 짧은 상태 이름과 그 아래 한 줄
  (String, String) get label {
    if (port == null) return ('키트 없음', 'USB 에 꽂기');
    if (conn < 2) return pairing ? ('짝지을 폰 기다림', '블루투스 · kasaphone') : ('폰 기다림', '아이폰 블루투스 켜기');
    final bits = [if (operator != null && operator!.isNotEmpty) operator!, if (signal >= 0) '신호 $signal', if (battery >= 0) '배터리 $battery'];
    return (call ? '통화 중' : '폰 연결됨', bits.join(' · '));
  }
}

class AppState extends ChangeNotifier {
  Kit? kit;
  final status = KitStatus();
  final voice = VoiceGateway();
  final duplexVoice = DuplexVoice();
  final SmsSource? sms = SmsSource.forThisMachine();
  final contacts = ContactBook();
  CallSession? call;
  final lines = <CallLine>[];
  List<Sms> messages = [];
  List<CallRecord> recent = [];
  DateTime? contactsSyncedAt;
  String? smsError;
  StreamSubscription? _kitSub, _vcardSub;
  final _vcardBuf = BytesBuilder();
  bool _pulled = false;
  Timer? _watch;
  Set<String> _seenPorts = {};

  void start() {
    contacts.load();
    if (contacts.mergeMacAddressBook() > 0) contacts.save();
    loadRecent();
    findKit();
    // 꽂는 순간 잡으려고 포트 목록이 바뀔 때만 다시 찾는다 — 상관없는 시리얼 장치를 자꾸 열면 리셋될 수 있다
    _watch = Timer.periodic(const Duration(seconds: 3), (_) {
      final now = SerialPort.availablePorts.toSet();
      if (kit == null && now.difference(_seenPorts).isNotEmpty) {
        findKit();
      } else if (kit == null && Config.kitRemote != null) {
        // 다른 컴퓨터의 키트는 꽂는 순간이 안 보이니, 터널이 다시 열릴 때까지 그쪽만 거듭 두드린다
        findKit(serial: false);
      }
      _seenPorts = now;
    });
    loadMessages();
  }

  bool _finding = false;

  Future<void> findKit({bool serial = true}) async {
    if (kit != null || _finding) return;
    _finding = true;
    final k = await Kit.find(serial: serial);
    _finding = false;
    if (k == null) return;
    kit = k;
    status.port = k.name;
    _kitSub = k.events.listen(_onKitEvent, onDone: () {
      kit = null;
      _pulled = false;
      status.port = null;
      notifyListeners();
    });
    _vcardSub = k.vcard.listen(_vcardBuf.add);
    k.command('status');
    notifyListeners();
  }

  void _onKitEvent(KitEvent e) {
    int n(int i) => e.args.length > i ? int.tryParse(e.args[i]) ?? -1 : -1;
    switch (e.name) {
      case 'conn':
        status.conn = n(0);
      case 'bonded' || 'paired':
        status.phone = e.args.isNotEmpty ? e.args.first : null;
        if (e.name == 'paired' && e.args.length > 1) {
          status.phoneName = e.args.sublist(1).join(' ');
          _phoneNameFile.writeAsStringSync(status.phoneName!);
        }
      case 'pairing':
        status.pairing = n(0) == 1;
      case 'signal':
        status.signal = n(0);
      case 'battery':
        status.battery = n(0);
      case 'operator':
        status.operator = e.args.join(' ');
      case 'call':
        status.call = n(0) == 1;
        if (!status.call) status.incoming = null;
      case 'setup':
        status.setup = n(0);
        if (status.setup == 1) _maybeAnswer();
      case 'ring':
        _maybeAnswer();
      case 'button':
        // 키트 앞판을 짧게 누르면 받기 모드가 꺼져 있어도 지금 울리는 전화를 받는다(끊기는 키트가 직접 한다)
        if (e.args.firstOrNull == 'short') _answerNow();
      case 'pbap':
        // 폰이 연락처 공유를 허락하면 한 번 받아 온다(키트를 꽂을 때마다)
        if (n(0) == 1 && !_pulled) {
          _pulled = true;
          _pull('contacts');
        }
      case 'contacts':
        final got = contacts.mergeVcards(utf8.decode(_vcardBuf.takeBytes(), allowMalformed: true));
        if (got > 0) {
          contacts.save();
          contactsSyncedAt = DateTime.now();
        }
        // 연락처 다음에 최근 통화 — PBAP 는 한 번에 하나만 당긴다
        _pull('history');
      case 'history':
        _mergeRecent(CallLog.parseVcards(utf8.decode(_vcardBuf.takeBytes(), allowMalformed: true)));
      case 'clip':
        status.incoming = e.args.isNotEmpty ? e.args.first : null;
    }
    notifyListeners();
  }

  /// 연락처에 있으면 이름, 없으면 번호 그대로
  String? nameOf(String number) => contacts.nameOf(number);

  void _pull(String what) {
    _vcardBuf.clear();
    kit?.command(what);
  }

  File get _phoneNameFile => File('${Config.dataDir.path}${Platform.pathSeparator}phone-name.txt');

  void loadRecent() {
    if (_phoneNameFile.existsSync()) status.phoneName = _phoneNameFile.readAsStringSync().trim();
    try {
      _mergeRecent(CallLog.readMac());
    } catch (_) {}
    try {
      _mergeRecent(CallLog.readOwn(Config.callsDir));
    } catch (_) {}
  }

  /// 지난 통화 녹음 듣기 — 두 줄(상대·우리)을 한 줄로 섞어 맥 스피커로 튼다
  Process? _player;
  String? playingPath;

  Future<void> playRecording(String? wav) async {
    _player?.kill();
    _player = null;
    playingPath = null;
    if (wav != null && File(wav).existsSync()) {
      final p = await Process.start(CallTap.sox, ['-q', wav, '-d', 'remix', '1,2']);
      _player = p;
      playingPath = wav;
      unawaited(p.exitCode.then((_) {
        if (identical(_player, p)) {
          _player = null;
          playingPath = null;
          notifyListeners();
        }
      }));
    }
    notifyListeners();
  }

  void _mergeRecent(List<CallRecord> add) {
    final by = {for (final r in recent) r.key: r};
    for (final r in add) {
      by[r.key] = r;
    }
    recent = by.values.toList()..sort((a, b) => b.at.compareTo(a.at));
    notifyListeners();
  }

  bool get busy => call != null && call!.phase != CallPhase.ended;

  /// 참이면 걸려 오는 전화를 앱이 받아 부른 에이전트에게 넘긴다(control.dart 의 /answering·/incoming)
  bool answering = false;
  String answerBrief = '';
  bool _answerSoon = false;

  /// /incoming 으로 받은 전화를 기다리는 에이전트 수
  int agentsWaiting = 0;

  void _maybeAnswer() {
    if (!answering || busy || _answerSoon) return;
    _answerSoon = true;
    // 번호(CLIP)는 첫 울림과 함께 오니 한 번은 울리게 둔다. 그 사이 건 사람이 끊으면 받지 않는다
    Timer(const Duration(seconds: 2), () {
      _answerSoon = false;
      if (answering) _answerNow();
    });
  }

  // 대답은 전이중 엔진이 하지만, 지켜볼 세션(wait-call)이 없으면 받지 않고 울리게 둔다 — 엔진은 그 세션이 아는
  // 일정·사정을 모르니 혼자 받으면 「전해 드리겠습니다」밖에 못 한다
  void _answerNow() {
    if (busy || status.setup != 1 || status.call || agentsWaiting == 0) return;
    startCall(status.incoming ?? '', answerBrief, incoming: true, maxLength: const Duration(minutes: 10));
  }

  /// [incoming] 이면 걸지 않고 울리는 전화를 받는다. [ownerLine] 은 상대가 주인 본인인 시험 통화다.
  /// 통화는 모두 나쵸 전이중 엔진이 듣고 말한다(2026-12-03 결정) — 빠른 모델이 대답하던 길은 앱에서 더 타지 않는다
  Future<void> startCall(String number, String brief,
      {bool incoming = false, Duration maxLength = const Duration(minutes: 8), bool ownerLine = false, String? name}) async {
    final k = kit;
    if (k == null || busy) return;
    lines.clear();
    final s = CallSession(
        kit: k,
        voice: voice,
        number: digits(number),
        brief: brief,
        incoming: incoming,
        maxLength: maxLength,
        // 슬랙 프로필에서 찾은 사람은 폰 연락처에 없다 — 대화창이 아는 이름을 엔진에 알려 준다
        name: name ?? nameOf(number),
        duplex: duplexVoice,
        ownerLine: ownerLine);
    call = s;
    s.tap.volume = volume;
    if (listening) unawaited(s.tap.play(true));
    s.lines.listen((l) {
      lines.add(l);
      notifyListeners();
    });
    s.phases.listen((_) => notifyListeners());
    notifyListeners();
    final started = DateTime.now();
    await s.run();
    // 맥의 통화 기록은 아이폰에서 넘어오다 멈추기도 하고(11/12 뒤로 안 옴), 키트 기록은 꽂을 때만 당겨 와, 앱이 건 통화가
    // 통화 목록에 안 보였다 — 끝나자마자 넣고 폰 기록도 다시 당긴다
    final up = s.connectedAt;
    _mergeRecent([
      CallRecord(started, digits(number), incoming ? (up == null ? CallKind.missed : CallKind.incoming) : CallKind.outgoing,
          up == null ? Duration.zero : DateTime.now().difference(up)),
    ]);
    if (kit != null && !busy) _pull('history');
    notifyListeners();
  }

  /// 화면의 「대신 말하기」 — 사람이 적은 말을 바로 나쵸 목소리로 한다
  void sayNow(String text) {
    if (text.trim().isNotEmpty) call?.speak(text.trim(), typed: true).catchError((_) => null);
  }

  /// 대신 전화 대화창 — 말로 누구에게 무슨 용건으로 걸지 정하고 건다
  late final CallAssistant assistant = CallAssistant(
    book: contacts,
    dial: (d) async {
      if (kit == null) return '키트가 안 꽂혀 있다';
      if (busy) return '이미 통화 중이다';
      final brief = d.brief;
      unawaited(startCall(d.number, brief, name: d.name.isEmpty ? null : d.name).then((_) {
        final c = call;
        if (c == null) return;
        // 끝나면 대화창으로 돌아와 결과를 보이고, 그 통화를 두고 계속 이야기할 수 있게 한다
        final talk = [
          for (final l in c.transcript)
            if (l.tag != 'update' && !l.text.startsWith('소리 나감'))
              '${switch (l.who) { Who.them => '상대', Who.me => l.tag == null ? '나' : Config.owner, Who.system => l.tag == 'hint' ? '지시' : '시스템' }}: ${l.heard}',
        ];
        closeCall();
        assistant.report(brief, talk);
      }));
      return null;
    },
  )..onChange = notifyListeners;

  /// 통화를 맥 스피커로 같이 듣는다 — 다음 통화에도 그대로 간다
  bool listening = false;
  double volume = 1;

  Future<void> setListening(bool on) async {
    listening = on;
    await call?.tap.play(on);
    notifyListeners();
  }

  void setVolume(double v) {
    volume = v;
    call?.tap.volume = v;
    notifyListeners();
  }

  /// 「직접 말하기」 — 맥 마이크로 통화에 직접 말한다. 마이크를 못 열면 그 까닭
  String? ownerError;
  Future<void> setTakeOver(bool on) async {
    ownerError = await call?.takeOver(on);
    notifyListeners();
  }

  void closeCall() {
    call = null;
    notifyListeners();
  }
  void endCall() => call?.end();

  /// 지난 통화 기록 파일들(새것부터)
  List<File> history() {
    final files = Config.callsDir.listSync().whereType<File>().where((f) => f.path.endsWith('.md')).toList();
    files.sort((a, b) => b.path.compareTo(a.path));
    return files;
  }

  Future<void> loadMessages() async {
    if (sms == null) {
      smsError = '이 기기의 문자 연결은 아직 없다';
      notifyListeners();
      return;
    }
    try {
      messages = (await sms!.recent(since: const Duration(days: 7))).reversed.toList();
      smsError = null;
    } catch (e) {
      smsError = '메시지 기록을 못 읽는다 — 시스템 설정 > 개인정보 보호 및 보안 > 전체 디스크 접근 에서 kasaphone 을 켠다';
    }
    notifyListeners();
  }

  Future<String> sendSms(String to, String body) async {
    final r = await sms!.send(to, body);
    await loadMessages();
    return r;
  }

  @override
  void dispose() {
    _watch?.cancel();
    _kitSub?.cancel();
    _vcardSub?.cancel();
    kit?.close();
    voice.close();
    duplexVoice.close();
    super.dispose();
  }
}
