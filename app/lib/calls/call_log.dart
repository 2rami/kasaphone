import 'dart:io';

import 'package:sqlite3/sqlite3.dart';

import '../config.dart';
import '../sms/sms.dart' show digits;

enum CallKind { outgoing, incoming, missed }

class CallRecord {
  final DateTime at;
  final String number;
  final CallKind kind;
  final Duration duration;
  CallRecord(this.at, this.number, this.kind, [this.duration = Duration.zero]);

  String get key => '${at.millisecondsSinceEpoch ~/ 60000}-${digits(number)}';
}

/// 폰의 최근 통화. 맥은 아이폰이 넘겨준 통화 기록 DB, 다른 기기는 키트가 PBAP 로 받은 cch.vcf
class CallLog {
  /// 앱이 건·받은 통화 — 통화마다 남기는 기록(`YYYYMMDD-HHMMSS-번호[-in].md`)과 녹음(.wav, 16kHz 스테레오)에서 짓는다.
  /// 맥 통화 기록은 아이폰에서 넘어오다 멈추기도 해(11/12 뒤로 안 옴) 앱이 건 통화가 통화 목록에 안 보였다
  static List<CallRecord> readOwn(Directory dir) {
    final out = <CallRecord>[];
    for (final f in dir.listSync().whereType<File>()) {
      final m = RegExp(r'(\d{8})-(\d{6})-(\d{9,12})(-in)?\.md$').firstMatch(f.path);
      if (m == null) continue;
      final d = m[1]!, t = m[2]!;
      final at = DateTime(int.parse(d.substring(0, 4)), int.parse(d.substring(4, 6)), int.parse(d.substring(6, 8)),
          int.parse(t.substring(0, 2)), int.parse(t.substring(2, 4)), int.parse(t.substring(4, 6)));
      final wav = File(f.path.replaceFirst(RegExp(r'\.md$'), '.wav'));
      final secs = wav.existsSync() ? (wav.lengthSync() - 44) / (16000 * 4) : 0.0;
      final kind = m[4] != null ? (secs > 0 ? CallKind.incoming : CallKind.missed) : CallKind.outgoing;
      out.add(CallRecord(at, m[3]!, kind, Duration(seconds: secs.round())));
    }
    return out;
  }

  static const _appleEpoch = 978307200;

  static List<CallRecord> readMac({Duration since = const Duration(days: 30)}) {
    if (!Platform.isMacOS) return [];
    final path = '${Config.home}/Library/Application Support/CallHistoryDB/CallHistory.storedata';
    if (!File(path).existsSync()) return [];
    final db = sqlite3.open(path, mode: OpenMode.readOnly);
    try {
      final cutoff = DateTime.now().subtract(since).millisecondsSinceEpoch / 1000 - _appleEpoch;
      final rows = db.select(
          'select ZDATE as d, ZADDRESS as a, ZORIGINATED as o, ZANSWERED as ans, ZDURATION as dur from ZCALLRECORD where ZDATE > ? order by ZDATE desc',
          [cutoff]);
      return [
        for (final r in rows)
          CallRecord(
            DateTime.fromMillisecondsSinceEpoch((((r['d'] as num) + _appleEpoch) * 1000).round()),
            (r['a'] as String?) ?? '',
            r['o'] == 1 ? CallKind.outgoing : (r['ans'] == 1 ? CallKind.incoming : CallKind.missed),
            Duration(seconds: ((r['dur'] as num?) ?? 0).round()),
          )
      ];
    } finally {
      db.close();
    }
  }

  /// PBAP 통화 기록(vCard 3.0). 시각은 「X-IRMC-CALL-DATETIME;MISSED:20261112T101500」 꼴
  static List<CallRecord> parseVcards(String text) {
    final unfolded = text.replaceAll(RegExp(r'\r?\n[ \t]'), '');
    final out = <CallRecord>[];
    for (final card in unfolded.split(RegExp(r'BEGIN:VCARD', caseSensitive: false)).skip(1)) {
      String? tel;
      DateTime? at;
      var kind = CallKind.missed;
      for (final raw in card.split(RegExp(r'\r?\n'))) {
        final i = raw.indexOf(':');
        if (i < 0) continue;
        final key = raw.substring(0, i).toUpperCase();
        final val = raw.substring(i + 1).trim();
        if ((key == 'TEL' || key.startsWith('TEL;')) && val.isNotEmpty) tel ??= val;
        if (key.startsWith('X-IRMC-CALL-DATETIME')) {
          kind = key.contains('DIALED')
              ? CallKind.outgoing
              : key.contains('RECEIVED')
                  ? CallKind.incoming
                  : CallKind.missed;
          final m = RegExp(r'(\d{4})(\d{2})(\d{2})T(\d{2})(\d{2})(\d{2})').firstMatch(val);
          if (m != null) {
            at = DateTime(int.parse(m[1]!), int.parse(m[2]!), int.parse(m[3]!), int.parse(m[4]!), int.parse(m[5]!), int.parse(m[6]!));
          }
        }
      }
      if (tel != null && at != null) out.add(CallRecord(at, tel, kind));
    }
    out.sort((a, b) => b.at.compareTo(a.at));
    return out;
  }
}
