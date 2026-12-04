#pragma once
// ATOM Matrix 앞판: 5x5 불(WS2812C, GPIO27)과 판 전체가 눌리는 버튼(GPIO39)

#include <stdbool.h>

typedef enum {
    PANEL_WAIT_PHONE,   // 짝지은 폰이 아직 안 붙었다
    PANEL_PAIRING,      // 새 폰을 기다린다
    PANEL_IDLE,         // 폰이 붙어 있다
    PANEL_RINGING,      // 전화가 걸려 온다
    PANEL_DIALING,      // 거는 중
    PANEL_CALL,         // 통화 중
} panel_mode_t;

typedef panel_mode_t (*panel_mode_fn)(void);
// 짧게 누르고 뗐을 때 false, 1.5초 넘게 누르고 있으면 그 순간 한 번 true
typedef void (*panel_button_fn)(bool long_press);

void panel_start(panel_mode_fn mode, panel_button_fn on_button);
