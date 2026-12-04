import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kasaphone/agent/call_session.dart';
import 'package:kasaphone/app_state.dart';
import 'package:kasaphone/kit/fake_line.dart';
import 'package:kasaphone/ui/agent.dart';
import 'package:kasaphone/ui/home.dart';
import 'package:kasaphone/ui/theme.dart';
import 'package:kasaphone/voice/gateway.dart';

Future<void> loadFonts() async {
  final body = FontLoader('Paperlogy');
  for (final w in ['4Regular', '5Medium', '6SemiBold', '7Bold']) {
    body.addFont(rootBundle.load('assets/fonts/Paperlogy-$w.ttf'));
  }
  await body.load();
  await (FontLoader('Anton')..addFont(rootBundle.load('assets/fonts/Anton-Regular.ttf'))).load();
}

void main() {
  // KASAPHONE_HOME_SHOT=폴더 를 주고 --update-goldens 로 돌리면 앱 첫 화면을 낮·밤 옷으로 떠 준다(창을 띄우지 않고 옷을 볼 때)
  testWidgets('첫 화면이 낮·밤 옷에서 넘치지 않는다', (tester) async {
    await loadFonts();
    final state = AppState();
    for (final (name, palette, brightness) in [('light', Palette.light, Brightness.light), ('dark', Palette.dark, Brightness.dark)]) {
      await tester.binding.setSurfaceSize(const Size(920, 640));
      await tester.pumpWidget(MaterialApp(debugShowCheckedModeBanner: false, theme: buildTheme(palette, brightness), home: Home(state: state)));
      // 그림은 시험에서 스스로 안 풀린다 — 미리 풀어 둬야 상표 그림이 찍힌다
      await tester.runAsync(() => precacheImage(const AssetImage('assets/mark.png'), tester.element(find.byType(Home))));
      // 옷은 0.2초에 걸쳐 바뀐다 — 바로 뜨면 앞 옷이 찍힌다
      await tester.pumpAndSettle();
      expect(find.text('KASA'), findsOneWidget);
      final dir = Platform.environment['KASAPHONE_HOME_SHOT'];
      if (dir != null) await expectLater(find.byType(Home), matchesGoldenFile(Uri.file('$dir/home-$name.png')));
    }
    await tester.pumpWidget(const SizedBox());
  });

  // 진짜 통화를 걸면 관문이 음성 서버 나쵸 목소리 서버를 켜니, 통화 화면은 여기서 그려 본다.
  // KASAPHONE_SHOT=경로.png 를 주고 --update-goldens 로 돌리면 그 자리에 화면을 떠 준다
  testWidgets('통화 화면에 같이 듣기·소리 크기·직접 말하기가 있다', (tester) async {
    await loadFonts();
    final state = AppState();
    final c = CallSession(kit: FakeLine(const []), voice: VoiceGateway(), number: '01000000666', brief: '시험')
      ..phase = CallPhase.talking
      ..connectedAt = DateTime.now();
    state.call = c;
    state.lines.addAll([
      CallLine(Who.them, '네, 예시 식당입니다.'),
      CallLine(Who.me, '토요일 저녁 6시에 두 명 예약 가능합니까?'),
      CallLine(Who.system, '사용자 님이 직접 말한다'),
      CallLine(Who.me, '아 그리고 창가 자리로 부탁드려요.', tag: 'owner'),
    ]);
    c.tap.themLevel.value = 0.72;
    c.tap.meLevel.value = 0.45;
    Future<void> show(double width) async {
      await tester.binding.setSurfaceSize(Size(width, 480));
      await tester.pumpWidget(MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: buildTheme(Palette.light, Brightness.light),
        home: Scaffold(body: LiveCall(state: state)),
      ));
    }

    // 앱 오른쪽 칸은 창 폭에 따라 460px 까지 좁아진다 — 넘치면 flutter 가 예외를 던져 시험이 깨진다
    await show(460);
    await show(860);
    expect(find.text('듣기'), findsOneWidget);
    expect(find.text('직접 말하기'), findsOneWidget);
    expect(find.text('상대'), findsWidgets);
    expect(find.text('나'), findsOneWidget);
    final shot = Platform.environment['KASAPHONE_SHOT'];
    if (shot != null) await expectLater(find.byType(LiveCall), matchesGoldenFile(Uri.file(shot)));
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('새 통화 화면은 대화창이고 좁은 창에서도 넘치지 않는다', (tester) async {
    final state = AppState();
    for (final width in [560.0, 760.0, 1100.0]) {
      await tester.binding.setSurfaceSize(Size(width, 640));
      await tester.pumpWidget(MaterialApp(
        theme: buildTheme(Palette.light, Brightness.light),
        home: Scaffold(body: AgentView(state: state, prefill: ValueNotifier(null))),
      ));
      expect(find.text('비서에게 말하기'), findsOneWidget);
      expect(find.text('걸 곳을 아직 안 정함'), findsOneWidget);
    }
    await tester.pumpWidget(const SizedBox());
  });
}
