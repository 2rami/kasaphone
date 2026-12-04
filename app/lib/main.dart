import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:tray_manager/tray_manager.dart';
import 'package:window_manager/window_manager.dart';

import 'app_state.dart';
import 'control.dart';
import 'ui/home.dart';
import 'ui/theme.dart';
import 'voice/asr_relay.dart';
import 'voice/gateway.dart';
import 'voice/resample.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final desktop = Platform.isMacOS || Platform.isWindows || Platform.isLinux;
  if (desktop) {
    await windowManager.ensureInitialized();
    await windowManager.waitUntilReadyToShow(
      const WindowOptions(size: Size(920, 640), minimumSize: Size(720, 480), title: 'kasaphone', center: true, titleBarStyle: TitleBarStyle.hidden),
      () async => windowManager.show(),
    );
    // 창을 닫아도 앱은 남는다(맥은 독, 윈도우·리눅스는 트레이) — 전화가 걸려 오거나 통화 중일 수 있어서
    await windowManager.setPreventClose(true);
  }
  final state = AppState()..start();
  // 빠르기 바꾸기를 JIT 가 처음 컴파일하는 데 0.3초 걸린다 — 첫 통화 첫 마디가 그만큼 늦지 않게 미리 한 번 돌린다
  for (final to in [8000, 16000]) {
    Resampler(VoiceGateway.ttsRate, to).process(Int16List(VoiceGateway.ttsRate));
  }
  ControlServer(state).start();
  if (desktop) AsrRelay().start();
  runApp(KasaphoneApp(state: state, desktop: desktop));
}

class KasaphoneApp extends StatefulWidget {
  final AppState state;
  final bool desktop;
  const KasaphoneApp({super.key, required this.state, required this.desktop});

  @override
  State<KasaphoneApp> createState() => _KasaphoneAppState();
}

class _KasaphoneAppState extends State<KasaphoneApp> with TrayListener, WindowListener {
  @override
  void initState() {
    super.initState();
    if (widget.desktop) {
      windowManager.addListener(this);
      // 맥은 독에 뜬다 — 트레이는 독이 없는 윈도우·리눅스에서만 쓴다
      if (!Platform.isMacOS) {
        trayManager.addListener(this);
        _setupTray();
      }
    }
  }

  Future<void> _setupTray() async {
    await trayManager.setIcon(Platform.isWindows ? 'assets/tray.ico' : 'assets/tray.png');
    await trayManager.setContextMenu(Menu(items: [
      MenuItem(key: 'open', label: '열기'),
      MenuItem.separator(),
      MenuItem(key: 'quit', label: '끝내기'),
    ]));
  }

  @override
  void onTrayIconMouseDown() => windowManager.show().then((_) => windowManager.focus());

  @override
  void onTrayIconRightMouseDown() => trayManager.popUpContextMenu();

  @override
  void onTrayMenuItemClick(MenuItem item) async {
    if (item.key == 'open') {
      await windowManager.show();
      await windowManager.focus();
    } else if (item.key == 'quit') {
      widget.state.dispose();
      await windowManager.setPreventClose(false);
      await windowManager.destroy();
    }
  }

  @override
  void onWindowClose() => windowManager.hide();

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      title: 'kasaphone',
      theme: buildTheme(Palette.light, Brightness.light),
      darkTheme: buildTheme(Palette.dark, Brightness.dark),
      home: Home(state: widget.state),
    );
  }
}
