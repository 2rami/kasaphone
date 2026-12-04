import 'dart:convert';
import 'dart:io';

import 'package:sqlite3/sqlite3.dart';

import '../config.dart';

class Sms {
  final DateTime at;
  final String who;
  final bool mine;
  final String service;
  final String text;
  Sms(this.at, this.who, this.mine, this.service, this.text);
}

/// 운영체제마다 문자 길이 다르다 — 맥은 메시지 앱(아이폰이 넘겨준 기록). 윈도우·리눅스는 기기 시험 뒤 붙인다.
abstract class SmsSource {
  Future<List<Sms>> recent({Duration since = const Duration(days: 3), String? from});

  /// 보내고, 실제로 나갔는지까지 확인해 돌려준다
  Future<String> send(String to, String body);

  static SmsSource? forThisMachine() => Platform.isMacOS ? MacMessages() : null;
}

/// 숫자만 남기고 국가 번호 +82 를 국내 꼴로. 1588·1661 같은 대표번호(8자리)에는 0 을 붙이지 않는다
String digits(String n) {
  final d = n.replaceAll(RegExp(r'\D'), '');
  if (!n.trimLeft().startsWith('+82') && !(d.startsWith('82') && d.length >= 10)) return d;
  final rest = d.substring(2);
  return rest.length == 8 && rest.startsWith('1') ? rest : '0$rest';
}

class MacMessages implements SmsSource {
  static const _appleEpoch = 978307200;
  String get _db => '${Config.home}/Library/Messages/chat.db';

  // 최근 macOS 는 본문을 text 대신 attributedBody(typedstream)에만 넣는다
  static String body(String? text, List<int>? ab) {
    if (text != null && text.isNotEmpty) return text;
    if (ab == null) return '';
    final key = 'NSString'.codeUnits;
    var i = -1;
    for (var k = 0; k + key.length <= ab.length; k++) {
      var ok = true;
      for (var j = 0; j < key.length; j++) {
        if (ab[k + j] != key[j]) {
          ok = false;
          break;
        }
      }
      if (ok) {
        i = k;
        break;
      }
    }
    if (i < 0) return '';
    var s = ab.sublist(i + key.length);
    final plus = s.indexOf(0x2b);
    if (plus < 0) return '';
    s = s.sublist(plus + 1);
    var n = s[0];
    s = s.sublist(1);
    if (n == 0x81) {
      n = s[0] | (s[1] << 8);
      s = s.sublist(2);
    } else if (n == 0x82) {
      n = s[0] | (s[1] << 8) | (s[2] << 16) | (s[3] << 24);
      s = s.sublist(4);
    }
    return utf8.decode(s.sublist(0, n.clamp(0, s.length)), allowMalformed: true);
  }

  @override
  Future<List<Sms>> recent({Duration since = const Duration(days: 3), String? from}) async {
    // 전체 디스크 접근 권한이 없으면 여기서 막힌다 — 시스템 설정 > 개인정보 보호 > 전체 디스크 접근에 kasaphone 을 켠다
    final db = sqlite3.open(_db, mode: OpenMode.readOnly);
    try {
      final cutoff = DateTime.now().subtract(since).millisecondsSinceEpoch ~/ 1000;
      final rows = db.select('''select m.date/1000000000+? as ts, h.id as who, m.is_from_me as mine, m.service as svc,
            m.text as text, m.attributedBody as ab
          from message m left join handle h on m.handle_id=h.ROWID
          where m.date/1000000000+? > ? order by m.date''', [_appleEpoch, _appleEpoch, cutoff]);
      final out = <Sms>[];
      for (final r in rows) {
        final who = (r['who'] as String?) ?? '';
        if (from != null && !digits(who).endsWith(digits(from))) continue;
        out.add(Sms(DateTime.fromMillisecondsSinceEpoch((r['ts'] as int) * 1000), who, r['mine'] == 1,
            (r['svc'] as String?) ?? '', body(r['text'] as String?, r['ab'] as List<int>?)));
      }
      return out;
    } finally {
      db.close();
    }
  }

  @override
  Future<String> send(String to, String body) async {
    final num = digits(to);
    final db = sqlite3.open(_db, mode: OpenMode.readOnly);
    final before = db.select('select max(ROWID) as m from message').first['m'] as int;
    db.close();
    // 맥의 SMS 전달은 막혀도 RCS 는 나갔다. 실패한 SMS 를 메시지 앱이 RCS 로 혼자 다시 보내 두 번 간 적도 있어 RCS 로 먼저 보낸다
    const script = '''on run {num, msg}
  tell application "Messages"
    set s to 1st service whose service type = RCS
    send msg to participant num of s
  end tell
end run''';
    final r = await Process.run('osascript', ['-e', script, num, body]);
    if (r.exitCode != 0) return '보내기 실패: ${r.stderr}'.trim();
    for (var i = 0; i < 30; i++) {
      await Future.delayed(const Duration(seconds: 1));
      final d = sqlite3.open(_db, mode: OpenMode.readOnly);
      final rows = d.select(
          'select is_sent, is_delivered, error from message where ROWID > ? and is_from_me=1 order by ROWID desc limit 1', [before]);
      d.close();
      if (rows.isEmpty) continue;
      final row = rows.first;
      if (row['is_sent'] == 1) return row['is_delivered'] == 1 ? '보냄 · 전달됨' : '보냄';
      if ((row['error'] as int) != 0) {
        return '아직 안 나감(error ${row['error']}) — 메시지 앱이 다시 보낼 수 있으니 1분 뒤 확인하고 다시 보낸다';
      }
    }
    return '확인 못 함 — 메시지 앱을 본다';
  }
}
