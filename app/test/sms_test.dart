import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:kasaphone/sms/sms.dart';

void main() {
  test('맥 메시지 기록을 읽는다(전체 디스크 접근 있는 셸에서만)', () async {
    if (!Platform.isMacOS) return;
    final got = await MacMessages().recent(since: const Duration(days: 2));
    expect(got, isNotEmpty);
    expect(got.where((s) => s.text.isNotEmpty), isNotEmpty, reason: 'attributedBody 를 풀어야 한다');
  });
}
