import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:kasaphone/contacts/contacts.dart';
import 'package:kasaphone/sms/sms.dart' show digits;
import 'package:kasaphone/ui/theme.dart' show prettyNumber;

void main() {
  test('번호 꼴', () {
    expect(digits('+82 10-0000-0333'), '01000000333');
    expect(digits('+8210000000'), '10000000');
    expect(digits('+82200000000'), '0200000000');
    expect(prettyNumber('+8210000000'), '1000-0000');
    expect(prettyNumber('+12025550100'), '+12025550100');
    expect(prettyNumber('+82200000000'), '02-0000-0000');
    expect(prettyNumber('12025550100'), '+12025550100');
  });

  test('PBAP vCard 3.0 에서 이름·번호를 뽑는다', () {
    final b = ContactBook();
    final n = b.mergeVcards('BEGIN:VCARD\r\nVERSION:3.0\r\nFN:예시 연락처\r\nN:예시;연락처;;;\r\nTEL;TYPE=CELL:+82 10-0000-0333\r\n'
        'END:VCARD\r\nBEGIN:VCARD\r\nVERSION:3.0\r\nN:;;;;\r\nTEL:114\r\nEND:VCARD\r\n'
        'BEGIN:VCARD\r\nVERSION:3.0\r\nFN:아주 긴 이름이\r\n  접혀서 온다\r\nTEL:010-0000-0222\r\nEND:VCARD\r\n');
    expect(n, 2);
    expect(b.nameOf('010-0000-0333'), '예시 연락처');
    expect(b.nameOf('+821000000333'), '예시 연락처');
    expect(b.nameOf('01000000222'), '아주 긴 이름이 접혀서 온다');
    expect(b.search('연락처').single.$2, '01000000333');
    expect(b.search('0333').single.$1, '예시 연락처');
  });

  test('맥 연락처 앱을 읽는다(전체 디스크 접근 있는 셸에서만)', () {
    if (!Platform.isMacOS) return;
    final b = ContactBook();
    expect(b.mergeMacAddressBook(), greaterThan(0));
  });
}
