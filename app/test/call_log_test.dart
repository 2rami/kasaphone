import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:kasaphone/calls/call_log.dart';

void main() {
  test('앱이 건·받은 통화를 기록 파일 이름과 녹음 길이로 짓는다', () {
    final dir = Directory.systemTemp.createTempSync('calls');
    File('${dir.path}/20200102-110000-01000000111.md').writeAsStringSync('');
    File('${dir.path}/20200102-110000-01000000111.wav').writeAsBytesSync(List.filled(44 + 16000 * 4 * 90, 0));
    File('${dir.path}/20200102-100000-01000000222-in.md').writeAsStringSync('');
    File('${dir.path}/20261118-205121-replay.md').writeAsStringSync('');
    final r = CallLog.readOwn(dir)..sort((a, b) => a.at.compareTo(b.at));
    expect(r.map((x) => (x.number, x.kind, x.duration.inSeconds)),
        [('01000000222', CallKind.missed, 0), ('01000000111', CallKind.outgoing, 90)]);
    dir.deleteSync(recursive: true);
  });

  test('PBAP 통화 기록을 읽는다', () {
    final r = CallLog.parseVcards('BEGIN:VCARD\r\nVERSION:3.0\r\nFN:\r\nTEL:010-0000-0333\r\nX-IRMC-CALL-DATETIME;MISSED:20200102T101500\r\nEND:VCARD\r\n'
        'BEGIN:VCARD\r\nVERSION:3.0\r\nTEL:114\r\nX-IRMC-CALL-DATETIME;TYPE=DIALED:20200102T183100\r\nEND:VCARD\r\n');
    expect(r.length, 2);
    expect(r.first.kind, CallKind.outgoing);
    expect(r.last.kind, CallKind.missed);
    expect(r.last.at, DateTime(2020, 1, 2, 10, 15));
  });

  test('맥 통화 기록(전체 디스크 접근 있는 셸에서만)', () {
    if (!Platform.isMacOS) return;
    expect(CallLog.readMac(since: const Duration(days: 30)), isNotEmpty);
  });
}
