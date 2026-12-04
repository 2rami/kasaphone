import 'dart:io';

/// 기기마다 같은 자리를 쓴다 — 맥·리눅스는 ~/.local/share·~/.config, 윈도우는 %APPDATA%.
class Config {
  static String get home => Platform.environment['HOME'] ?? Platform.environment['USERPROFILE'] ?? '.';

  static Directory get dataDir {
    final base = Platform.isWindows
        ? '${Platform.environment['APPDATA']}\\kasaphone'
        : '$home/.local/share/kasaphone';
    return Directory(base)..createSync(recursive: true);
  }

  static Directory get callsDir => Directory('${dataDir.path}${Platform.pathSeparator}calls')..createSync(recursive: true);

  /// 에이전트가 kasaphone CLI 로 통화를 잡는 창구(127.0.0.1). 카사펫 목소리 서버 8797 옆자리
  static const controlPort = 8798;

  /// 키트를 다른 컴퓨터에 꽂았을 때 그쪽 다리(bridge/kit_bridge.py)로 가는 터널 끝 `호스트:포트`.
  /// 데이터 폴더의 kit-remote.txt 한 줄 — 파인더에서 띄워도 읽히게 환경 변수가 아니라 파일이다
  static String? get kitRemote {
    final f = File('${dataDir.path}${Platform.pathSeparator}kit-remote.txt');
    final v = f.existsSync() ? f.readAsStringSync().trim() : '';
    return v.contains(':') ? v : null;
  }

  static String? get openGatewayKey {
    final f = File(Platform.isWindows ? '$home\\.config\\opengateway.key' : '$home/.config/opengateway.key');
    return f.existsSync() ? f.readAsStringSync().trim() : null;
  }

  static String? setting(String name) {
    final value = Platform.environment[name]?.trim();
    return value == null || value.isEmpty ? null : value;
  }

  static final owner = setting('KASAPHONE_OWNER') ?? '사용자';
  static final voiceHost = setting('KASAPHONE_VOICE_HOST') ?? 'voice-server';
  static const gatewayPort = 18120;
  // 통화 대답을 짓는 OpenGateway 모델 — 통화 맥락을 넣은 짧은 대답에서 26개 중 가장 빨랐다(중간 0.14초, 2026-11-16).
  // 가끔 몇 초씩 늦어 그때는 둘째로 빠른 모델(중간 0.32초)로 넘긴다
  static const fastModel = 'deepseek/deepseek-v4.1-flash-ultrafast';
  static const backupModel = 'qwen/qwen-flash';

  // 보기 고르기(Jev) — 통화 맞장구 고르기 0.12~0.17초(2026-11-16). typesafe/jev-1.13 은 이 키로 401
  static final judgeModel = setting('KASAPHONE_JUDGE_MODEL');

  /// 통합 귀의 받아쓰기 중계(asr_relay.dart): 귀가 첫째로 부르는 음성 서버 자리·보내는 모델 이름 → OpenGateway 모델
  static const earAsrPort = 8021, asrRelayPort = 8796;
  static const earAsrModel = 'Qwen/Qwen3-ASR-1.7B';
  static final asrModel = setting('KASAPHONE_ASR_MODEL');

  /// 나쵸 전이중 엔진(음성 서버 nacho-duplex `duplex_rt.py --serve`)의 안쪽 http 자리와, 이 맥에서 그리로 여는 터널 끝
  static const duplexRemotePort = 8799, duplexPort = 18760;

  /// 엔진 주소에 드는 열쇠 — 주소가 곧 열쇠라 레포에 두지 않는다(~/.config/nacho-duplex.token 한 줄)
  static String? get duplexToken {
    final f = File(Platform.isWindows ? '$home\\.config\\nacho-duplex.token' : '$home/.config/nacho-duplex.token');
    final v = f.existsSync() ? f.readAsStringSync().trim() : '';
    return RegExp(r'^[0-9a-f]+$').hasMatch(v) ? v : null;
  }

  /// 관문에 미리 구운 전화용 말 묶음(음성 서버 ~/kasavoice/clips/phone, 원본은 레포의 clips/phone.json — kasaphone clips 로 굽는다)
  static const clipSet = 'phone';
}
