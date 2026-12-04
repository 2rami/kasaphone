import 'dart:typed_data';

import 'link.dart';

/// 통화 회선 하나. 진짜는 ATOM 키트(Kit), 시험용은 FakeLine 이 맡는다.
abstract class PhoneLine {
  Stream<KitEvent> get events;

  /// 상대 목소리. 폰의 소리 시계로 틀(7.5ms)마다 [rate] 로 온다
  Stream<Int16List> get audio;

  /// 지금 통화 소리의 표본 수/초 — 폰이 광대역(mSBC)을 고르면 16000, 협대역(CVSD)이면 8000.
  /// [sendAudio] 도 이 빠르기로 보낸다
  int get rate;
  void dial(String number);
  void answer();
  void hangUp();
  void dtmf(String keys);

  /// 통화는 이어져 있는데 폰이 통화 소리 길을 닫았을 때 다시 열어 달라고 한다
  void reopenAudio();

  /// 우리 목소리 한 조각([rate])
  void sendAudio(Int16List pcm);

  /// 받는 사람이 「끊긴다」고 할 때 줄 쪽 탓인지 가르는 계측 한 줄(지난번 부른 뒤로 센 것)
  String takeWireReport();
}
