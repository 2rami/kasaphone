#pragma once
// ATOM 의 USB 시리얼 칩은 FTDI 를 흉내 내는 칩이라 115200 을 넘기면 글자가 깨진다(921600·460800·230400 실측 실패).
// 그 속도에 16bit PCM(16kB/s)은 안 들어가서 소리는 전화망 표준 μ-law 로 반을 줄여 보낸다(8kB/s).
// 컴퓨터와 USB 시리얼(UART0, 115200 8N1)로 주고받는 틀. 앱 쪽 `app/lib/kit/link.dart` 와 같아야 한다.
//
//   0xA5 0x5A | 종류 1바이트 | 길이 2바이트(LE) | 내용 | 내용의 XOR
//
// 'C' 컴퓨터→키트 명령(ASCII), 'E' 키트→컴퓨터 사건(ASCII), 'A' 양방향 통화 소리(G.711 μ-law 8kHz 모노, 한 바이트 = 한 샘플 — 키트→컴퓨터는 맨 앞 1바이트가 틀 순번)
// 'M' 양방향 광대역 통화 소리(mSBC 57바이트 틀) — 키트→컴퓨터는 순번 1바이트 + 틀 하나(폰이 깨진 틀을 주면 순번만), 컴퓨터→키트는 틀 여러 개를 이어서, 'L' 사람용 줄, 'V' 연락처

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#define LINK_COMMAND 'C'
#define LINK_EVENT 'E'
#define LINK_AUDIO 'A'
#define LINK_LOG 'L'
#define LINK_MSBC 'M'
#define LINK_VCARD 'V'   // 키트→컴퓨터, 폰에서 받은 연락처 vCard 조각(이어 붙이면 한 덩이)
#define LINK_MAX_PAYLOAD 4096
#define LINK_SHORT_PAYLOAD 512 // 연락처 말고 모든 틀(명령·사건·소리)

typedef void (*link_command_cb_t)(const char *line);

// 줄 시험(통화 소리 부하) — 끝나면 「linktest sent N rx good G bad B」 사건
void link_test(int ms, int len);

void link_start(link_command_cb_t on_command);
void link_send(uint8_t type, const void *data, size_t len);
void link_event(const char *fmt, ...) __attribute__((format(printf, 1, 2)));
void link_log(const char *fmt, ...) __attribute__((format(printf, 1, 2)));

// 컴퓨터가 보낸 우리 목소리를 꺼낸다. 모자라면 그만큼 0(침묵)으로 채운다.
// len 은 16bit PCM 바이트 수.
void link_mic_read(uint8_t *out, size_t len);
void link_mic_clear(void);
// 컴퓨터가 보낸 우리 목소리가 아직 남아 있으면 참 — 앞판 불이 「말하는 중」을 보인다
bool link_mic_playing(void);
// 지난 통화 소리 동안의 끊김·넘침 횟수를 사건 「mic gaps N drops M」으로 알리고 0 으로 돌린다.
void link_mic_report(void);

// 폰에서 온 16bit PCM 한 틀을 μ-law 로 줄여 컴퓨터로 보낸다.
void link_send_audio(const uint8_t *pcm, size_t len);

#define MSBC_FRAME 57
// 광대역: 폰에서 온 mSBC 틀을 그대로 컴퓨터로(깨진 틀이면 NULL), 컴퓨터가 지은 틀 하나를 꺼낸다(없으면 무음 틀)
void link_send_msbc(const uint8_t *frame);
void link_msbc_read(uint8_t *out);
