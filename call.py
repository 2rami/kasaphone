"""kasaphone call — 사용자 아이폰 번호로 전화를 걸어 AI 비서가 대신 통화한다.

길: 맥 「iPhone 통화」로 걸고(tel: 배너의 「통화」를 누른다), 통화 소리는 BlackHole 16ch 로 kasavoice 귀에,
kasavoice 목소리는 BlackHole 2ch 로 통화 마이크에 잇는다. 한 마디마다 빠른 모델이 용건(--brief)에 맞춰 대답한다.
통화 중 끼어들기: CTL/say 에 글을 쓰면 다음 차례에 그 말을 하고, CTL/end 를 만들면 인사 뒤 끊는다.
"""
import json
import os
import subprocess
import sys
import time
import urllib.request
from pathlib import Path

GATEWAY = "http://127.0.0.1:18120"
EAR, MOUTH = "BlackHole 16ch", "BlackHole 2ch"
KASAVOICE = str(Path.home() / ".local/bin/kasavoice")
VENV_PY = str(Path.home() / ".local/share/kasavoice/venv/bin/python")
LOGS = Path.home() / ".local/share/kasaphone/calls"
CTL = LOGS / "ctl"
BANNER = Path(__file__).with_name("banner.applescript")
OWNER = os.getenv("KASAPHONE_OWNER", "").strip() or "사용자"
DISCLOSE = f"안녕하세요, {OWNER} 님을 대신해 전화드린 AI 비서입니다. 통화 내용은 받아쓰기됩니다."

RULES = f"""너는 {OWNER} 님을 대신해 전화를 건 AI 비서다. 아래 [용건]을 이루는 것이 목표다.
- 한 번에 한두 문장, 짧은 존댓말 구어체. 목록·기호·이모지 없이 말로만.
- [용건]에 없는 사실은 지어내지 않는다. 모르는 것을 물으면 「확인해서 다시 연락드리겠습니다」.
- 돈을 내거나 예약·주문을 확정하지 않는다. 「{OWNER} 님께 확인한 뒤 연락드리겠습니다」.
- AI 냐고 물으면 그렇다고 답한다.
- 자동 응답이 번호를 누르라고 하면 그 차례엔 [번호:1] 처럼 그 표시만 쓴다.
- 용건을 다 들었거나 상대가 마치자고 하면 감사 인사를 하고 맨 끝에 [끝] 을 붙인다.
- 잘 안 들렸으면 다시 말씀해 달라고 한다."""


def sh(*cmd, check=False):
    return subprocess.run(cmd, capture_output=True, text=True, check=check)


def http(method, path, body=None, timeout=60):
    req = urllib.request.Request(GATEWAY + path, method=method, data=json.dumps(body).encode() if body else None,
                                 headers={"Content-Type": "application/json"})
    return json.load(urllib.request.urlopen(req, timeout=timeout))


def llm(model, messages):
    key = (Path.home() / ".config/opengateway.key").read_text().strip()
    for m in (model, "anthropic/claude-haiku-5-5"):
        body = {"model": m, "max_tokens": 300, "messages": messages}
        if "deepseek" in m or "glm" in m:
            body["thinking"] = {"type": "disabled"}
        try:
            req = urllib.request.Request("https://apis.opengateway.ai/v1/chat/completions", data=json.dumps(body).encode(),
                                         headers={"Authorization": f"Bearer {key}", "Content-Type": "application/json"})
            text = json.load(urllib.request.urlopen(req, timeout=15))["choices"][0]["message"]["content"] or ""
            if text.strip():
                return text.strip()
        except Exception as e:
            print(f"  (모델 {m} 실패: {type(e).__name__})", flush=True)
    return "죄송합니다, 잠시 연결이 고르지 않습니다. 다시 한 번 말씀해 주시겠어요?"


def devices():
    return sh("SwitchAudioSource", "-a").stdout.splitlines()


def dtmf(keys):
    # 통화 마이크 자리(BlackHole 2ch)에 키패드 음을 직접 흘린다 — ARS 는 소리로 누른 번호를 알아듣는다
    code = f"""
import numpy as np, sounddevice as sd
F={{'1':(697,1209),'2':(697,1336),'3':(697,1477),'4':(770,1209),'5':(770,1336),'6':(770,1477),
   '7':(852,1209),'8':(852,1336),'9':(852,1477),'*':(941,1209),'0':(941,1336),'#':(941,1477)}}
sr=48000; out=[]
for k in {keys!r}:
    t=np.arange(int(sr*0.2))/sr; a,b=F[k]
    out += [0.4*(np.sin(2*np.pi*a*t)+np.sin(2*np.pi*b*t))/2, np.zeros(int(sr*0.12))]
sd.play(np.concatenate(out).astype(np.float32), sr, device={MOUTH!r}); sd.wait()
"""
    sh(VENV_PY, "-c", code)


def press(which, within=0.0):
    """배너는 tel: 을 연 뒤 1~4초 걸려 뜬다 — 정해진 시간 동안 다시 찾아 누른다."""
    end = time.time() + within
    while True:
        r = sh("osascript", str(BANNER), which).stdout.strip()
        if r.startswith("pressed") or time.time() >= end:
            return r
        time.sleep(0.5)


def hang_up():
    for name in ("종료", "통화 종료", "끊기", "End", "End Call"):
        if (r := press(name)).startswith("pressed"):
            return r
    return "끊는 버튼 못 찾음 — 보이는 버튼: " + press("__list__")


def run(num, brief, model, max_min):
    if EAR not in devices() or MOUTH not in devices():
        sys.exit(f"{EAR}·{MOUTH} 가 있어야 한다 — brew install --cask blackhole-16ch")
    LOGS.mkdir(parents=True, exist_ok=True)
    CTL.mkdir(exist_ok=True)
    for f in CTL.iterdir():
        f.unlink()
    log = LOGS / f"{time.strftime('%Y%m%d-%H%M%S')}-{num}.md"
    saved = (sh("SwitchAudioSource", "-c", "-t", "input").stdout.strip(), sh("SwitchAudioSource", "-c", "-t", "output").stdout.strip())

    def note(who, text):
        line = f"[{time.strftime('%H:%M:%S')}] {who}: {text}"
        print(line, flush=True)
        with log.open("a") as f:
            f.write(line + "\n")

    note("용건", brief.replace("\n", " / "))
    sh(KASAVOICE, "off")
    on = sh(KASAVOICE, "on", "--in", EAR, "--out", MOUTH)
    print(on.stdout.strip(), flush=True)
    msgs = [{"role": "system", "content": f"{RULES}\n\n[용건]\n{brief}"}]
    try:
        http("GET", "/hear?wait=0.1&rich=0")   # 걸기 전 귀에 쌓인 것 비우기
        sh("open", f"tel://{num}")
        dialed = press("통화", within=10)
        note("시스템", f"걸기 {dialed}")
        if not dialed.startswith("pressed"):
            return note("시스템", "통화 배너가 안 떠 걸지 못했다")
        # 기본 장치를 BlackHole 로 바꿔 둔 채 tel: 을 열면 배너가 아예 안 뜬다 — 건 다음에 바꾼다
        sh("SwitchAudioSource", "-t", "input", "-s", MOUTH)
        sh("SwitchAudioSource", "-t", "output", "-s", EAR)
        time.sleep(1)
        note("시스템", "통화 중 버튼: " + press("__list__"))
        deadline = time.time() + max_min * 60
        heard, quiet, opened = "", 0, False
        while time.time() < deadline:
            if (CTL / "end").exists():
                heard = heard or "(사용자가 끝내라고 함)"
                msgs.append({"role": "user", "content": "[시스템] 지금 인사하고 통화를 마쳐라."})
            if not heard:
                try:
                    r = http("GET", f"/hear?wait={40 if not opened else 15}&rich=0", timeout=70)
                except Exception as e:
                    note("시스템", f"귀가 끊겼다 {type(e).__name__} — 끊는다")
                    break
                said = [it["text"] for it in r["items"] if it["kind"] in ("turn", "interrupt") and it["text"].strip()]
                heard = " ".join(said)
            if not heard and not (CTL / "end").exists():
                quiet += 1
                if quiet >= (2 if not opened else 3):
                    note("시스템", "아무 말이 없어 끊는다")
                    break
                heard = "(조용함)"
            else:
                quiet = 0
            if heard and heard != "(조용함)":
                note("상대", heard)
            if (CTL / "say").exists():
                reply = (CTL / "say").read_text().strip()
                (CTL / "say").unlink()
            else:
                msgs.append({"role": "user", "content": f"[상대] {heard}" if heard != "(조용함)" else "[상대가 말이 없다 — 「여보세요?」 정도로 확인]"})
                reply = llm(model, msgs)
            heard = ""
            if not opened:
                reply = f"{DISCLOSE} {reply}" if "[번호:" not in reply else reply
                opened = True
            msgs.append({"role": "assistant", "content": reply})
            if "[번호:" in reply:
                keys = reply.split("[번호:")[1].split("]")[0].strip()
                note("나", f"(키패드 {keys})")
                dtmf(keys)
                continue
            end = "[끝]" in reply or (CTL / "end").exists()
            text = reply.replace("[끝]", "").strip()
            if text:
                note("나", text)
                try:
                    r = http("POST", "/say", {"text": text}, timeout=120)
                except Exception as e:
                    note("시스템", f"입이 끊겼다 {type(e).__name__} — 끊는다")
                    break
                if r.get("status") == "cut":
                    heard = r.get("heard", "")
            if end:
                time.sleep(1.5)
                break
        else:
            note("시스템", f"{max_min}분이 넘어 끊는다")
    finally:
        note("시스템", f"끊기 {hang_up()}")
        sh("SwitchAudioSource", "-t", "input", "-s", saved[0])
        sh("SwitchAudioSource", "-t", "output", "-s", saved[1])
        sh(KASAVOICE, "off")
    if "] 상대:" not in log.read_text():
        print(f"\n상대 말이 없어 요약을 건너뛴다. 기록: {log}", flush=True)
        return
    summary = llm(model, [{"role": "system", "content": "통화 기록을 용건에 비춰 한국어로 짧게 정리한다: 결과 한 줄, 알아낸 것, 약속한 것, 다음에 할 일. 없는 내용은 쓰지 않는다."},
                          {"role": "user", "content": log.read_text()}])
    with log.open("a") as f:
        f.write("\n## 요약\n" + summary + "\n")
    print(f"\n## 요약\n{summary}\n\n기록: {log}", flush=True)
