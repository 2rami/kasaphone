#include "link.h"

#include <stdarg.h>
#include <stdlib.h>
#include <stdio.h>
#include <string.h>

#include "driver/uart.h"
#include "esp_timer.h"
#include "freertos/FreeRTOS.h"
#include "freertos/semphr.h"
#include "freertos/stream_buffer.h"
#include "freertos/task.h"

#define PORT UART_NUM_0
#define BAUD 115200
// 1초 분량(PCM). 컴퓨터는 늘 0.5초가 남게 채운다 — 컴퓨터 쪽 앱이 화면 일로 잠깐 멈춰도 바닥나지 않게
#define MIC_BYTES (8000 * 2)

static SemaphoreHandle_t s_tx;
static StreamBufferHandle_t s_mic;
static QueueHandle_t s_cmds;
static link_command_cb_t s_on_command;

void link_send(uint8_t type, const void *data, size_t len)
{
    if (len > LINK_MAX_PAYLOAD) {
        return;
    }
    uint8_t head[5] = {0xA5, 0x5A, type, (uint8_t)(len & 0xff), (uint8_t)(len >> 8)};
    uint8_t x = 0;
    const uint8_t *p = data;
    for (size_t i = 0; i < len; i++) {
        x ^= p[i];
    }
    xSemaphoreTake(s_tx, portMAX_DELAY);
    uart_write_bytes(PORT, head, sizeof(head));
    if (len) {
        uart_write_bytes(PORT, data, len);
    }
    uart_write_bytes(PORT, &x, 1);
    xSemaphoreGive(s_tx);
}

static void vsend(uint8_t type, const char *fmt, va_list ap)
{
    char line[256];
    int n = vsnprintf(line, sizeof(line), fmt, ap);
    if (n < 0) {
        return;
    }
    link_send(type, line, n < (int)sizeof(line) ? (size_t)n : sizeof(line) - 1);
}

void link_event(const char *fmt, ...)
{
    va_list ap;
    va_start(ap, fmt);
    vsend(LINK_EVENT, fmt, ap);
    va_end(ap);
}

void link_log(const char *fmt, ...)
{
    va_list ap;
    va_start(ap, fmt);
    vsend(LINK_LOG, fmt, ap);
    va_end(ap);
}

static uint8_t ulaw_encode(int16_t pcm)
{
    int sign = (pcm >> 8) & 0x80;
    int s = sign ? -(int)pcm : pcm;
    if (s > 32635) {
        s = 32635;
    }
    s += 0x84;
    int exp = 7;
    for (int mask = 0x4000; !(s & mask) && exp > 0; exp--, mask >>= 1) {
    }
    return (uint8_t)~(sign | (exp << 4) | ((s >> (exp + 3)) & 0x0F));
}

static int16_t ulaw_decode(uint8_t u)
{
    u = ~u;
    int s = ((((u & 0x0F) << 3) + 0x84) << ((u >> 4) & 7)) - 0x84;
    return (int16_t)(u & 0x80 ? -s : s);
}

// 키트→컴퓨터 소리 틀의 순번 — USB 칩이 컴퓨터가 보내는 동안 이쪽 틀을 몇 % 흘리니 컴퓨터가 빈자리를 알아 메운다
static uint8_t s_seq;

// 블루투스 작업 줄의 스택에서 불리니 작은 버퍼로 나눠 보낸다(SCO 한 틀은 수십~수백 바이트)
void link_send_audio(const uint8_t *pcm, size_t len)
{
    uint8_t out[1 + 256];
    size_t total = len / 2;
    for (size_t at = 0; at < total; at += sizeof(out) - 1) {
        size_t n = total - at < sizeof(out) - 1 ? total - at : sizeof(out) - 1;
        out[0] = s_seq++;
        for (size_t i = 0; i < n; i++) {
            const uint8_t *b = pcm + 2 * (at + i);
            out[1 + i] = ulaw_encode((int16_t)(b[0] | b[1] << 8));
        }
        link_send(LINK_AUDIO, out, n + 1);
    }
}

// 말하는 도중에 완충이 바닥난 횟수(빈 소리를 끼움)와 넘쳐 버린 횟수 — 받는 사람이 「끊긴다」고 할 때 어느 쪽인지 가른다
static unsigned s_gaps, s_drops;
static bool s_played;
static volatile int64_t s_dry_at; // 소리를 내다 바닥난 시각(µs), 0 이면 없음

void link_mic_read(uint8_t *out, size_t len)
{
    size_t got = xStreamBufferReceive(s_mic, out, len, 0);
    if (got < len) {
        memset(out + got, 0, len - got);
        if (s_played) {
            s_dry_at = esp_timer_get_time();
        }
    }
    s_played = got == len;
}

// mSBC 로 0 을 지은 틀(BlueZ·PipeWire 의 무음 틀과 같다) — 컴퓨터 목소리가 아직 없을 때 대신 보낸다
static const uint8_t k_msbc_silence[MSBC_FRAME] = {
    0xad, 0x00, 0x00, 0xc5, 0x00, 0x00, 0x00, 0x00, 0x77, 0x6d, 0xb6, 0xdd, 0xdb, 0x6d, 0xb7, 0x76, 0xdb, 0x6d, 0xdd,
    0xb6, 0xdb, 0x77, 0x6d, 0xb6, 0xdd, 0xdb, 0x6d, 0xb7, 0x76, 0xdb, 0x6d, 0xdd, 0xb6, 0xdb, 0x77, 0x6d, 0xb6, 0xdd,
    0xdb, 0x6d, 0xb7, 0x76, 0xdb, 0x6d, 0xdd, 0xb6, 0xdb, 0x77, 0x6d, 0xb6, 0xdd, 0xdb, 0x6d, 0xb7, 0x76, 0xdb, 0x6c,
};

void link_send_msbc(const uint8_t *frame)
{
    uint8_t out[1 + MSBC_FRAME];
    out[0] = s_seq++;
    if (frame) {
        memcpy(out + 1, frame, MSBC_FRAME);
    }
    link_send(LINK_MSBC, out, frame ? sizeof(out) : 1);
}

void link_msbc_read(uint8_t *out)
{
    size_t got = 0;
    if (xStreamBufferBytesAvailable(s_mic) >= MSBC_FRAME) {
        got = xStreamBufferReceive(s_mic, out, MSBC_FRAME, 0);
    }
    if (got < MSBC_FRAME) {
        memcpy(out, k_msbc_silence, MSBC_FRAME);
        if (s_played) {
            s_dry_at = esp_timer_get_time();
        }
    }
    s_played = got == MSBC_FRAME;
}

void link_mic_report(void)
{
    link_event("mic gaps %u drops %u", s_gaps, s_drops);
    s_gaps = s_drops = 0;
}

void link_mic_clear(void)
{
    xStreamBufferReset(s_mic);
}

// 넘치면 오래된 것이 아니라 새것을 통째로 버린다 — 반만 들어가면 표본(2바이트)·mSBC 틀(57바이트) 경계가 어긋나
// 그 뒤 소리가 모두 깨진다
static void put_mic(const void *data, size_t n)
{
    if (xStreamBufferSpacesAvailable(s_mic) < n) {
        s_drops++;
        return;
    }
    xStreamBufferSend(s_mic, data, n, 0);
}

bool link_mic_playing(void)
{
    return s_mic && xStreamBufferBytesAvailable(s_mic) > 0;
}

// 바닥난 뒤 1초 안에 목소리가 또 오면 말 도중에 끊긴 것이다. 말이 끝날 때마다 마지막 틀이 덜 차는 것은 세지 않는다
static void note_refill(void)
{
    if (s_dry_at) {
        if (esp_timer_get_time() - s_dry_at < 1000000) {
            s_gaps++;
        }
        s_dry_at = 0;
    }
}

static void deliver(uint8_t type, const uint8_t *p, size_t len)
{
    if (type == LINK_MSBC) {
        if (len % MSBC_FRAME == 0) {
            note_refill();
            put_mic(p, len);
        }
    } else if (type == LINK_AUDIO) {
        note_refill();
        int16_t pcm[256];
        for (size_t at = 0; at < len; at += 256) {
            size_t n = len - at < 256 ? len - at : 256;
            for (size_t i = 0; i < n; i++) {
                pcm[i] = ulaw_decode(p[at + i]);
            }
            put_mic(pcm, n * 2);
        }
    } else if (type == LINK_COMMAND) {
        char *line = malloc(len + 1);
        if (!line) {
            return;
        }
        memcpy(line, p, len);
        line[len] = 0;
        if (xQueueSend(s_cmds, &line, 0) != pdTRUE) {
            free(line);
        }
    }
}

static unsigned s_rx_good, s_rx_bad;

// 매직 바이트로 틀을 다시 맞추는 받기 줄. 부트 ROM 글이나 끊긴 조각은 버린다
static void rx_task(void *arg)
{
    static uint8_t frame[LINK_MAX_PAYLOAD];
    uint8_t buf[512];
    enum { M0, M1, TYPE, L0, L1, BODY, SUM } st = M0;
    uint8_t type = 0, x = 0;
    size_t len = 0, at = 0;
    for (;;) {
        int n = uart_read_bytes(PORT, buf, sizeof(buf), pdMS_TO_TICKS(20));
        for (int i = 0; i < n; i++) {
            uint8_t b = buf[i];
            switch (st) {
            case M0: st = b == 0xA5 ? M1 : M0; break;
            case M1: st = b == 0x5A ? TYPE : (b == 0xA5 ? M1 : M0); break;
            case TYPE: type = b; st = L0; break;
            case L0: len = b; st = L1; break;
            case L1:
                len |= (size_t)b << 8;
                at = 0;
                x = 0;
                // 컴퓨터가 보내는 명령·소리 틀은 짧다. 깨진 길이 칸을 믿고 4KB 를 기다리면 그동안 소리가 멈춘다
                st = len > LINK_SHORT_PAYLOAD ? M0 : (len ? BODY : SUM);
                break;
            case BODY:
                frame[at++] = b;
                x ^= b;
                if (at == len) {
                    st = SUM;
                }
                break;
            case SUM:
                if (b == x) {
                    s_rx_good++;
                    deliver(type, frame, len);
                } else {
                    s_rx_bad++;
                }
                st = M0;
                break;
            }
        }
    }
}

// 줄 시험: 통화 때처럼 7.5ms 마다 len 바이트 소리 틀을 ms 동안 보내며, 그동안 컴퓨터가 보낸 틀 중 깨진 수를 센다.
// USB 시리얼 칩(CH552 가 FTDI 흉내)이 양방향으로 얼마나 버티는지 폰 없이 잰다
static int s_test_ms, s_test_len;

static void test_task(void *arg)
{
    uint8_t buf[256];
    for (int i = 0; i < (int)sizeof(buf); i++) {
        buf[i] = (uint8_t)(i * 37 + 11);
    }
    unsigned good0 = s_rx_good, bad0 = s_rx_bad, sent = 0;
    int64_t t0 = esp_timer_get_time();
    while (esp_timer_get_time() - t0 < (int64_t)s_test_ms * 1000) {
        while (esp_timer_get_time() < t0 + (int64_t)sent * 7500) {
            vTaskDelay(1);
        }
        link_send(LINK_AUDIO, buf, s_test_len);
        sent++;
    }
    vTaskDelay(pdMS_TO_TICKS(300));
    link_event("linktest sent %u rx good %u bad %u", sent, s_rx_good - good0, s_rx_bad - bad0);
    link_mic_clear();
    s_gaps = s_drops = 0;
    vTaskDelete(NULL);
}

void link_test(int ms, int len)
{
    s_test_ms = ms;
    s_test_len = len < 1 ? 1 : (len > 256 ? 256 : len);
    xTaskCreate(test_task, "link_test", 3072, NULL, 4, NULL);
}

// 명령은 블루투스 API 를 부르니 받기 줄을 막지 않게 따로 돈다
static void cmd_task(void *arg)
{
    char *line;
    for (;;) {
        if (xQueueReceive(s_cmds, &line, portMAX_DELAY) == pdTRUE) {
            s_on_command(line);
            free(line);
        }
    }
}

void link_start(link_command_cb_t on_command)
{
    s_on_command = on_command;
    s_tx = xSemaphoreCreateMutex();
    s_mic = xStreamBufferCreate(MIC_BYTES, 1);
    s_cmds = xQueueCreate(16, sizeof(char *));
    uart_config_t cfg = {
        .baud_rate = BAUD,
        .data_bits = UART_DATA_8_BITS,
        .parity = UART_PARITY_DISABLE,
        .stop_bits = UART_STOP_BITS_1,
        .flow_ctrl = UART_HW_FLOWCTRL_DISABLE,
        .source_clk = UART_SCLK_DEFAULT,
    };
    uart_driver_install(PORT, 4096, 8192, 0, NULL, 0);
    uart_param_config(PORT, &cfg);
    xTaskCreate(rx_task, "link_rx", 4096, NULL, 12, NULL);
    xTaskCreate(cmd_task, "link_cmd", 4096, NULL, 5, NULL);
}
