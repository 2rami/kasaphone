#include "panel.h"

#include <string.h>

#include "driver/gpio.h"
#include "driver/rmt_tx.h"
#include "esp_timer.h"
#include "freertos/FreeRTOS.h"
#include "freertos/task.h"

#include "link.h"

#define LED_GPIO 27
#define BTN_GPIO 39
#define N 25
// 아크릴 판 바로 밑이라 밝으면 눈부시고 뜨거워진다 — M5Stack 은 20 안팎을 권한다
#define BRIGHT 24
#define LONG_MS 1500

static rmt_channel_handle_t s_chan;
static rmt_encoder_handle_t s_enc;
static uint8_t s_rgb[N][3], s_sent[N * 3];
static panel_mode_fn s_mode;
static panel_button_fn s_on_button;

static void leds_init(void)
{
    rmt_tx_channel_config_t cfg = {
        .gpio_num = LED_GPIO,
        .clk_src = RMT_CLK_SRC_DEFAULT,
        .resolution_hz = 10000000, // 0.1µs 단위
        // 블루투스 인터럽트에 RMT 채움이 밀리면 색이 한 번 튄다 — 메모리를 크게 잡아 채우는 횟수를 줄인다
        .mem_block_symbols = 256,
        .trans_queue_depth = 2,
    };
    rmt_bytes_encoder_config_t enc = {
        .bit0 = {.level0 = 1, .duration0 = 3, .level1 = 0, .duration1 = 9},
        .bit1 = {.level0 = 1, .duration0 = 9, .level1 = 0, .duration1 = 3},
        .flags.msb_first = 1,
    };
    if (rmt_new_tx_channel(&cfg, &s_chan) != ESP_OK || rmt_new_bytes_encoder(&enc, &s_enc) != ESP_OK ||
        rmt_enable(s_chan) != ESP_OK) {
        link_event("error panel leds");
        s_chan = NULL;
    }
}

// 바뀐 때만 보낸다 — 보낼 때마다 위의 튐이 생길 수 있다
static void leds_show(void)
{
    if (!s_chan) {
        return;
    }
    uint8_t grb[N * 3];
    for (int i = 0; i < N; i++) {
        grb[i * 3] = s_rgb[i][1] * BRIGHT / 255;
        grb[i * 3 + 1] = s_rgb[i][0] * BRIGHT / 255;
        grb[i * 3 + 2] = s_rgb[i][2] * BRIGHT / 255;
    }
    if (!memcmp(grb, s_sent, sizeof(grb))) {
        return;
    }
    memcpy(s_sent, grb, sizeof(grb));
    rmt_transmit_config_t tc = {.loop_count = 0};
    rmt_transmit(s_chan, s_enc, s_sent, sizeof(s_sent), &tc);
    rmt_tx_wait_all_done(s_chan, 100);
}

static void px(int x, int y, uint8_t r, uint8_t g, uint8_t b, int level)
{
    if (x < 0 || x > 4 || y < 0 || y > 4) {
        return;
    }
    s_rgb[y * 5 + x][0] = r * level / 255;
    s_rgb[y * 5 + x][1] = g * level / 255;
    s_rgb[y * 5 + x][2] = b * level / 255;
}

// 0..255..0 을 period 동안 한 번
static int breathe(int64_t ms, int period)
{
    int p = ms % period;
    int half = period / 2;
    return p < half ? p * 255 / half : (period - p) * 255 / half;
}

// 5x5 그림. 'X' 가 켜지는 칸이고 나머지는 꺼진다 — 고양이 눈은 꺼진 칸이다(나쵸가 고양이다)
typedef const char *const sprite_t[5];
static sprite_t CAT = {"X...X", "XXXXX", "X.X.X", "XXXXX", ".XXX."};
static sprite_t CAT_SHUT = {"X...X", "XXXXX", "XXXXX", "XXXXX", ".XXX."};
static sprite_t CAT_TALK = {"X...X", "XXXXX", "X.X.X", "XX.XX", ".X.X."};
static sprite_t CAT_WINK_L = {"X...X", "XXXXX", "XXX.X", "XXXXX", ".XXX."};
static sprite_t CAT_WINK_R = {"X...X", "XXXXX", "X.XXX", "XXXXX", ".XXX."};
static sprite_t BELL_L = {"..X..", ".XXX.", ".XXX.", "XXXXX", ".X..."};
static sprite_t BELL_R = {"..X..", ".XXX.", ".XXX.", "XXXXX", "...X."};
static sprite_t HEART = {".X.X.", "XXXXX", "XXXXX", ".XXX.", "..X.."};

#define NACHO 255, 110, 0

static void sprite(sprite_t s, int dx, uint8_t r, uint8_t g, uint8_t b, int level)
{
    for (int y = 0; y < 5; y++) {
        for (int x = 0; x < 5; x++) {
            if (s[y][x] == 'X') {
                px(x + dx, y, r, g, b, level);
            }
        }
    }
}

static uint32_t rnd(void)
{
    static uint32_t seed = 0x2545F491;
    seed = seed * 1664525 + 1013904223;
    return seed >> 8;
}

// 2.5~5.5초마다 0.15초 눈을 감는다
static bool blinking(int64_t ms)
{
    static int64_t next = 3000;
    if (ms >= next + 150) {
        next = ms + 2500 + rnd() % 3000;
    }
    return ms >= next;
}

// 말하는 동안 입이 0.09~0.2초마다 열렸다 닫힌다. 소리 크기는 못 잰다(광대역은 키트에서 풀지 않는다)
static bool mouth_open(int64_t ms)
{
    static int64_t flip;
    static bool open;
    if (ms >= flip) {
        open = !open;
        flip = ms + 90 + rnd() % 110;
    }
    return open;
}

static void draw(panel_mode_t mode, int64_t ms, bool held, bool long_hit)
{
    memset(s_rgb, 0, sizeof(s_rgb));
    if (held) {
        // 누르는 동안 하트 — 길게 눌러 짝짓기로 넘어가면 파랗게
        if (long_hit) {
            sprite(HEART, 0, 0, 80, 255, 255);
        } else {
            sprite(HEART, 0, 255, 40, 120, 255);
        }
        return;
    }
    switch (mode) {
    case PANEL_WAIT_PHONE:
        // 눈 감고 자는 고양이가 천천히 숨쉰다
        sprite(CAT_SHUT, 0, NACHO, 30 + breathe(ms, 4000) * 120 / 255);
        break;
    case PANEL_PAIRING: {
        // 새 친구를 찾는 파란 고양이 — 양쪽 눈을 번갈아 찡긋
        static sprite_t *const winks[4] = {&CAT, &CAT_WINK_L, &CAT, &CAT_WINK_R};
        sprite(*winks[(ms / 500) % 4], 0, 0, 90, 255, 255);
        break;
    }
    case PANEL_IDLE:
        sprite(blinking(ms) ? CAT_SHUT : CAT, 0, NACHO, 200);
        break;
    case PANEL_RINGING: {
        // 따르릉 — 종이 0.4초 흔들리고 0.4초 쉰다
        int p = ms % 800;
        bool left = (p / 70) % 2;
        sprite(p < 400 ? (left ? BELL_L : BELL_R) : BELL_L, 0, 0, 255, 60, p < 400 ? 255 : 120);
        break;
    }
    case PANEL_DIALING:
        // 신호 가는 중 — 점 셋이 차례로 밝아진다
        for (int k = 0; k < 3; k++) {
            px(k * 2, 2, NACHO, (ms / 250) % 3 == k ? 255 : 50);
        }
        break;
    case PANEL_CALL:
        // 통화 중엔 귀 끝이 빨갛다. 우리 목소리가 나가는 동안 입을 뻐끔거린다
        if (link_mic_playing()) {
            sprite(mouth_open(ms) ? CAT_TALK : CAT, 0, NACHO, 255);
        } else {
            sprite(blinking(ms) ? CAT_SHUT : CAT, 0, NACHO, 255);
        }
        px(0, 0, 255, 0, 0, 255);
        px(4, 0, 255, 0, 0, 255);
        break;
    }
}

static void panel_task(void *arg)
{
    bool raw_prev = false, held = false, long_hit = false;
    int64_t down_at = 0;
    for (int tick = 0;; tick++) {
        vTaskDelay(pdMS_TO_TICKS(10));
        int64_t ms = esp_timer_get_time() / 1000;
        // 눌리면 0(판 아래에 끌어올림 저항). 두 번 연달아 같아야 믿는다
        bool raw = gpio_get_level(BTN_GPIO) == 0;
        if (raw == raw_prev && raw != held) {
            held = raw;
            if (held) {
                down_at = ms;
                long_hit = false;
            } else if (!long_hit && ms - down_at >= 30) {
                s_on_button(false);
            }
        }
        raw_prev = raw;
        if (held && !long_hit && ms - down_at >= LONG_MS) {
            long_hit = true;
            s_on_button(true);
        }
        if (tick % 4 == 0) {
            draw(s_mode(), ms, held, long_hit);
            leds_show();
        }
    }
}

void panel_start(panel_mode_fn mode, panel_button_fn on_button)
{
    s_mode = mode;
    s_on_button = on_button;
    gpio_config_t io = {.pin_bit_mask = 1ULL << BTN_GPIO, .mode = GPIO_MODE_INPUT};
    gpio_config(&io);
    leds_init();
    memset(s_sent, 0xff, sizeof(s_sent)); // 첫 그림은 꼭 보낸다
    xTaskCreate(panel_task, "panel", 3072, NULL, 2, NULL);
}
