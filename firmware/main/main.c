// kasaphone 키트: 아이폰에게는 차량 핸즈프리(HFP)로 보이고, 컴퓨터와는 USB 시리얼로 명령·사건·통화 소리를 주고받는다.
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "esp_bt.h"
#include "esp_bt_device.h"
#include "esp_bt_main.h"
#include "esp_heap_caps.h"
#include "esp_gap_bt_api.h"
#include "esp_hf_client_api.h"
#include "esp_pbac_api.h"
#include "freertos/FreeRTOS.h"
#include "freertos/task.h"
#include "nvs_flash.h"

#include "link.h"
#include "panel.h"

#define VERSION "0.5"
#define NAME "kasaphone"

static esp_bd_addr_t s_peer;
static bool s_have_peer;
static int s_conn = ESP_HF_CLIENT_CONNECTION_STATE_DISCONNECTED;
static int s_audio = ESP_HF_CLIENT_AUDIO_STATE_DISCONNECTED;
static int s_call, s_setup, s_held;
// 폰 표시값은 바뀔 때만 오니 앱이 늦게 붙어도 보이게 들고 있다가 hello 때 다시 준다
static int s_service = -1, s_signal = -1, s_battery = -1;
static volatile esp_hf_sync_conn_hdl_t s_sco;
static esp_pbac_conn_hdl_t s_pba;

static const char *addr(const uint8_t *a, char *out)
{
    sprintf(out, "%02x:%02x:%02x:%02x:%02x:%02x", a[0], a[1], a[2], a[3], a[4], a[5]);
    return out;
}

static bool parse_addr(const char *s, esp_bd_addr_t out)
{
    unsigned v[6];
    if (sscanf(s, "%x:%x:%x:%x:%x:%x", &v[0], &v[1], &v[2], &v[3], &v[4], &v[5]) != 6) {
        return false;
    }
    for (int i = 0; i < 6; i++) {
        out[i] = (uint8_t)v[i];
    }
    return true;
}

// 짝지은 폰이 있으면 그 폰만 받는다 — 남의 폰이 아무 때나 붙지 않게
static void refresh_bond(void)
{
    int n = esp_bt_gap_get_bond_device_num();
    s_have_peer = false;
    if (n > 0) {
        esp_bd_addr_t list[4];
        int k = n > 4 ? 4 : n;
        if (esp_bt_gap_get_bond_device_list(&k, list) == ESP_OK && k > 0) {
            memcpy(s_peer, list[0], sizeof(esp_bd_addr_t));
            s_have_peer = true;
        }
    }
}

static bool s_pairing;

static void set_pairing(bool on)
{
    s_pairing = on;
    esp_bt_gap_set_scan_mode(ESP_BT_CONNECTABLE, on ? ESP_BT_GENERAL_DISCOVERABLE : ESP_BT_NON_DISCOVERABLE);
    link_event("pairing %d", on ? 1 : 0);
}

static void say_hello(void)
{
    char a[18], p[18];
    link_event("hello %s %s", addr(esp_bt_dev_get_address(), a), VERSION);
    if (s_have_peer) {
        link_event("bonded %s", addr(s_peer, p));
    }
    link_event("conn %d %s", s_conn, s_have_peer ? addr(s_peer, p) : "-");
    link_event("audio %d", s_audio);
    link_event("call %d", s_call);
    link_event("setup %d", s_setup);
    link_event("held %d", s_held);
    // 앱이 키트가 켜진 뒤에 포트를 열면 부팅 때의 사건들을 놓친다
    link_event("pairing %d", s_pairing ? 1 : 0);
    if (s_conn >= ESP_HF_CLIENT_CONNECTION_STATE_SLC_CONNECTED) {
        if (s_service >= 0) {
            link_event("service %d", s_service);
        }
        if (s_signal >= 0) {
            link_event("signal %d", s_signal);
        }
        if (s_battery >= 0) {
            link_event("battery %d", s_battery);
        }
    }
}

static void gap_cb(esp_bt_gap_cb_event_t event, esp_bt_gap_cb_param_t *param)
{
    char a[18];
    switch (event) {
    case ESP_BT_GAP_AUTH_CMPL_EVT:
        if (param->auth_cmpl.stat == ESP_BT_STATUS_SUCCESS) {
            link_event("paired %s %s", addr(param->auth_cmpl.bda, a), (char *)param->auth_cmpl.device_name);
            refresh_bond();
            set_pairing(false);
        } else {
            link_event("authfail %d", param->auth_cmpl.stat);
        }
        break;
    case ESP_BT_GAP_CFM_REQ_EVT:
        // 숫자를 보여 줄 화면이 없어 Just Works — 폰에는 「연결」 확인만 뜬다. 짝짓기 모드(판 길게 누름)일 때만 받는다 —
        // 아무 때나 받으면 근처 누구든 짝지어 블루투스 시리얼로 통화 소리·연락처를 가져갈 수 있다
        esp_bt_gap_ssp_confirm_reply(param->cfm_req.bda, s_pairing);
        break;
    default:
        break;
    }
}

static volatile bool s_msbc;

// 광대역: 스택이 H2 머리를 떼고 준 mSBC 틀(뒤에 덧붙은 바이트가 있을 수 있다)을 넘기고 컴퓨터가 지은 틀 하나를 돌려준다
static void audio_cb_msbc(esp_hf_sync_conn_hdl_t hdl, esp_hf_audio_buff_t *buf, bool bad)
{
    link_send_msbc(bad || buf->data_len < MSBC_FRAME ? NULL : buf->data);
    esp_hf_client_audio_buff_free(buf);
    esp_hf_audio_buff_t *out = esp_hf_client_audio_buff_alloc(MSBC_FRAME);
    if (!out) {
        return;
    }
    link_msbc_read(out->data);
    out->data_len = MSBC_FRAME;
    if (esp_hf_client_audio_data_send(hdl, out) != ESP_OK) {
        esp_hf_client_audio_buff_free(out);
    }
}

// 폰이 통화 소리 한 틀을 줄 때마다 컴퓨터로 넘기고, 같은 길이의 우리 목소리를 한 틀 돌려준다.
// 올리는 소리가 폰의 소리 시계를 따르니 두 기기 시계가 어긋나도 쌓이거나 비지 않는다.
static void audio_cb(esp_hf_sync_conn_hdl_t hdl, esp_hf_audio_buff_t *buf, bool bad)
{
    if (s_msbc) {
        audio_cb_msbc(hdl, buf, bad);
        return;
    }
    uint16_t len = buf->data_len;
    if (!bad && len) {
        link_send_audio(buf->data, len);
    }
    esp_hf_client_audio_buff_free(buf);
    if (!len) {
        return;
    }
    esp_hf_audio_buff_t *out = esp_hf_client_audio_buff_alloc(len);
    if (!out) {
        return;
    }
    link_mic_read(out->data, len);
    out->data_len = len;
    if (esp_hf_client_audio_data_send(hdl, out) != ESP_OK) {
        esp_hf_client_audio_buff_free(out);
    }
}

static void hf_cb(esp_hf_client_cb_event_t event, esp_hf_client_cb_param_t *param)
{
    char a[18];
    switch (event) {
    case ESP_HF_CLIENT_CONNECTION_STATE_EVT:
        s_conn = param->conn_stat.state;
        link_event("conn %d %s", s_conn, addr(param->conn_stat.remote_bda, a));
        if (s_conn == ESP_HF_CLIENT_CONNECTION_STATE_SLC_CONNECTED) {
            // 키트에는 스피커·마이크가 없어 폰의 메아리 제거가 소리만 깎는다
            esp_hf_client_send_nrec();
            esp_pbac_connect(param->conn_stat.remote_bda);
        }
        break;
    case ESP_HF_CLIENT_AUDIO_STATE_EVT:
        s_audio = param->audio_stat.state;
        if (s_audio == ESP_HF_CLIENT_AUDIO_STATE_CONNECTED || s_audio == ESP_HF_CLIENT_AUDIO_STATE_CONNECTED_MSBC) {
            s_msbc = s_audio == ESP_HF_CLIENT_AUDIO_STATE_CONNECTED_MSBC;
            s_sco = param->audio_stat.sync_conn_handle;
            link_mic_clear();
            esp_hf_client_register_audio_data_callback(audio_cb);
        } else if (s_audio == ESP_HF_CLIENT_AUDIO_STATE_DISCONNECTED) {
            s_sco = 0;
            link_mic_report();
        }
        link_event("audio %d %d", s_audio, param->audio_stat.preferred_frame_size);
        break;
    case ESP_HF_CLIENT_CIND_CALL_EVT:
        s_call = param->call.status;
        link_event("call %d", s_call);
        break;
    case ESP_HF_CLIENT_CIND_CALL_SETUP_EVT:
        s_setup = param->call_setup.status;
        link_event("setup %d", s_setup);
        break;
    case ESP_HF_CLIENT_CIND_CALL_HELD_EVT:
        s_held = param->call_held.status;
        link_event("held %d", s_held);
        break;
    case ESP_HF_CLIENT_CIND_SERVICE_AVAILABILITY_EVT:
        s_service = param->service_availability.status;
        link_event("service %d", s_service);
        break;
    case ESP_HF_CLIENT_CIND_SIGNAL_STRENGTH_EVT:
        s_signal = param->signal_strength.value;
        link_event("signal %d", s_signal);
        break;
    case ESP_HF_CLIENT_CIND_ROAMING_STATUS_EVT:
        link_event("roam %d", param->roaming.status);
        break;
    case ESP_HF_CLIENT_CIND_BATTERY_LEVEL_EVT:
        s_battery = param->battery_level.value;
        link_event("battery %d", s_battery);
        break;
    case ESP_HF_CLIENT_COPS_CURRENT_OPERATOR_EVT:
        link_event("operator %s", param->cops.name ? param->cops.name : "");
        break;
    case ESP_HF_CLIENT_CLIP_EVT:
        link_event("clip %s", param->clip.number ? param->clip.number : "");
        break;
    case ESP_HF_CLIENT_CCWA_EVT:
        link_event("ccwa %s", param->ccwa.number ? param->ccwa.number : "");
        break;
    case ESP_HF_CLIENT_CLCC_EVT:
        link_event("clcc %d %d %d %d %s", param->clcc.idx, param->clcc.dir, param->clcc.status, param->clcc.mpty,
                   param->clcc.number ? param->clcc.number : "");
        break;
    case ESP_HF_CLIENT_RING_IND_EVT:
        link_event("ring");
        break;
    case ESP_HF_CLIENT_AT_RESPONSE_EVT:
        link_event("at %d %d", param->at_response.code, param->at_response.cme);
        break;
    case ESP_HF_CLIENT_VOLUME_CONTROL_EVT:
        link_event("volume %d %d", param->volume_control.type, param->volume_control.volume);
        break;
    default:
        break;
    }
}

// 이름(N·FN)과 번호(TEL)만 — 사진까지 받으면 수 MB 라 시리얼로 몇 분 걸린다. 통화 기록엔 시각(X-IRMC-CALL-DATETIME)을 더한다
#define PB_SELECT ((1ULL << 0) | (1ULL << 1) | (1ULL << 2) | (1ULL << 7))
#define CALL_TIME (1ULL << 28)

// 연락처와 통화 기록은 같은 'V' 틀로 오니, 끝 사건 이름으로 무엇이었는지 알린다
static const char *s_pull_kind = "contacts";

static esp_err_t pull(const char *kind, const char *path, uint64_t select, uint16_t max)
{
    if (!s_pba) {
        return ESP_ERR_INVALID_STATE;
    }
    esp_pbac_pull_phone_book_app_param_t p = {0};
    p.include_property_selector = 1;
    p.property_selector = select;
    p.include_format = 1;
    p.format = 1;   // vCard 3.0 — 한글 이름이 UTF-8 로 온다
    if (max) {
        p.include_max_list_count = 1;
        p.max_list_count = max;
    }
    s_pull_kind = kind;
    return esp_pbac_pull_phone_book(s_pba, path, &p);
}

static void pba_cb(esp_pbac_event_t event, esp_pbac_param_t *param)
{
    switch (event) {
    case ESP_PBAC_CONNECTION_STATE_EVT:
        s_pba = param->conn_stat.connected ? param->conn_stat.handle : 0;
        link_event("pbap %d", param->conn_stat.connected ? 1 : 0);
        break;
    case ESP_PBAC_PULL_PHONE_BOOK_RESPONSE_EVT: {
        const uint8_t *d = (const uint8_t *)param->pull_phone_book_rsp.data;
        size_t n = param->pull_phone_book_rsp.data_len;
        if (param->pull_phone_book_rsp.result == ESP_PBAC_SUCCESS) {
            for (size_t at = 0; at < n; at += LINK_MAX_PAYLOAD) {
                link_send(LINK_VCARD, d + at, n - at > LINK_MAX_PAYLOAD ? LINK_MAX_PAYLOAD : n - at);
            }
        }
        if (param->pull_phone_book_rsp.final) {
            link_event("%s %d", s_pull_kind, param->pull_phone_book_rsp.result);
        }
        break;
    }
    default:
        break;
    }
}

static void on_command(const char *line)
{
    char cmd[16] = {0}, arg[64] = {0};
    sscanf(line, "%15s %63[^\n]", cmd, arg);
    esp_err_t r = ESP_OK;
    if (!strcmp(cmd, "dial")) {
        r = arg[0] ? esp_hf_client_dial(arg) : ESP_ERR_INVALID_ARG;
    } else if (!strcmp(cmd, "redial")) {
        r = esp_hf_client_dial(NULL);
    } else if (!strcmp(cmd, "answer")) {
        r = esp_hf_client_answer_call();
    } else if (!strcmp(cmd, "hangup")) {
        r = esp_hf_client_reject_call();     // 울리는 전화 거절과 통화 끊기가 같은 AT+CHUP
    } else if (!strcmp(cmd, "dtmf")) {
        r = arg[0] ? esp_hf_client_send_dtmf(arg[0]) : ESP_ERR_INVALID_ARG;
    } else if (!strcmp(cmd, "clcc")) {
        r = esp_hf_client_query_current_calls();
    } else if (!strcmp(cmd, "audio")) {
        // 「audio off」 면 통화 소리가 폰으로 돌아간다 — 사람이 폰으로 직접 받을 때
        r = !s_have_peer ? ESP_ERR_INVALID_STATE
            : !strcmp(arg, "off") ? esp_hf_client_disconnect_audio(s_peer) : esp_hf_client_connect_audio(s_peer);
    } else if (!strcmp(cmd, "connect")) {
        esp_bd_addr_t a;
        if (arg[0] && parse_addr(arg, a)) {
            r = esp_hf_client_connect(a);
        } else {
            r = s_have_peer ? esp_hf_client_connect(s_peer) : ESP_ERR_INVALID_STATE;
        }
    } else if (!strcmp(cmd, "disconnect")) {
        r = s_have_peer ? esp_hf_client_disconnect(s_peer) : ESP_ERR_INVALID_STATE;
    } else if (!strcmp(cmd, "pair")) {
        set_pairing(strcmp(arg, "off") != 0);
    } else if (!strcmp(cmd, "forget")) {
        if (s_have_peer) {
            esp_hf_client_disconnect(s_peer);
            esp_bt_gap_remove_bond_device(s_peer);
        }
        refresh_bond();
        set_pairing(true);
    } else if (!strcmp(cmd, "contacts")) {
        r = pull("contacts", "telecom/pb.vcf", PB_SELECT, 0);
    } else if (!strcmp(cmd, "history")) {
        // 걸고·받고·놓친 전화를 합친 최근 기록(cch)
        r = pull("history", "telecom/cch.vcf", PB_SELECT | CALL_TIME, 200);
    } else if (!strcmp(cmd, "status")) {
        say_hello();
    } else if (!strcmp(cmd, "mem")) {
        link_event("mem free %u min %u big %u", (unsigned)esp_get_free_heap_size(),
                   (unsigned)esp_get_minimum_free_heap_size(), (unsigned)heap_caps_get_largest_free_block(MALLOC_CAP_8BIT));
    } else if (!strcmp(cmd, "linktest")) {
        int ms = 10000, len = 60;
        sscanf(arg, "%d %d", &ms, &len);
        link_test(ms, len);
    } else {
        r = ESP_ERR_NOT_SUPPORTED;
    }
    if (r != ESP_OK) {
        link_event("error %s %s", cmd, esp_err_to_name(r));
    }
}

static panel_mode_t panel_mode(void)
{
    if (s_call) {
        return PANEL_CALL;
    }
    if (s_setup == 1) {
        return PANEL_RINGING;
    }
    if (s_setup == 2 || s_setup == 3) {
        return PANEL_DIALING;
    }
    if (s_pairing) {
        return PANEL_PAIRING;
    }
    return s_conn >= ESP_HF_CLIENT_CONNECTION_STATE_SLC_CONNECTED ? PANEL_IDLE : PANEL_WAIT_PHONE;
}

// 짧게: 통화 중·거는 중이면 끊는다. 울릴 때 받는 것은 앱이 한다 — 키트엔 스피커·마이크가 없어, 앱이 안 떠 있을 때
// 받으면 건 사람이 빈 소리만 듣는다. 길게: 새 폰 짝짓기를 켜고 끈다
static void on_button(bool long_press)
{
    if (long_press) {
        link_event("button long");
        set_pairing(!s_pairing);
        return;
    }
    link_event("button short");
    if (s_call || s_setup == 2 || s_setup == 3) {
        esp_hf_client_reject_call();
    }
}

// 폰이 멀어졌다 돌아오면 다시 붙는다. 폰 쪽에서 먼저 붙어 오기도 하지만 늘 그러진 않는다
static void reconnect_task(void *arg)
{
    for (;;) {
        vTaskDelay(pdMS_TO_TICKS(10000));
        if (s_have_peer && s_conn == ESP_HF_CLIENT_CONNECTION_STATE_DISCONNECTED) {
            esp_hf_client_connect(s_peer);
        }
    }
}

void app_main(void)
{
    esp_err_t r = nvs_flash_init();
    if (r == ESP_ERR_NVS_NO_FREE_PAGES || r == ESP_ERR_NVS_NEW_VERSION_FOUND) {
        nvs_flash_erase();
        nvs_flash_init();
    }
    link_start(on_command);
    panel_start(panel_mode, on_button);

    esp_bt_controller_mem_release(ESP_BT_MODE_BLE);
    esp_bt_controller_config_t bt_cfg = BT_CONTROLLER_INIT_CONFIG_DEFAULT();
    if (esp_bt_controller_init(&bt_cfg) != ESP_OK || esp_bt_controller_enable(ESP_BT_MODE_CLASSIC_BT) != ESP_OK) {
        link_event("error bt controller");
        return;
    }
    esp_bluedroid_config_t bd_cfg = BT_BLUEDROID_INIT_CONFIG_DEFAULT();
    if (esp_bluedroid_init_with_cfg(&bd_cfg) != ESP_OK || esp_bluedroid_enable() != ESP_OK) {
        link_event("error bluedroid");
        return;
    }

    esp_bt_gap_set_device_name(NAME);
    esp_bt_gap_register_callback(gap_cb);
    esp_bt_io_cap_t iocap = ESP_BT_IO_CAP_NONE;
    esp_bt_gap_set_security_param(ESP_BT_SP_IOCAP_MODE, &iocap, sizeof(iocap));
    // 차량 키트로 보이게 — 폰 설정의 「통화 소리」 목록에 핸즈프리로 뜬다
    esp_bt_cod_t cod = {.major = ESP_BT_COD_MAJOR_DEV_AV, .minor = 0x02, .service = ESP_BT_COD_SRVC_AUDIO};
    esp_bt_gap_set_cod(cod, ESP_BT_SET_COD_ALL);

    esp_hf_client_register_callback(hf_cb);
    esp_hf_client_init();
    esp_pbac_register_callback(pba_cb);
    esp_pbac_init();

    refresh_bond();
    set_pairing(!s_have_peer);
    say_hello();
    if (s_have_peer) {
        esp_hf_client_connect(s_peer);
    }
    xTaskCreate(reconnect_task, "reconnect", 3072, NULL, 3, NULL);
}
