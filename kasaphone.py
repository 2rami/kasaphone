"""kasaphone — 아이폰 문자·통화를 이 맥에서 읽고 보낸다. 아이폰이 맥으로 넘겨 준 기록(메시지 앱·통화 기록)을 쓴다.

  kasaphone sms [--since 3d] [--from 번호] [-n 30]     받은·보낸 문자(SMS·iMessage·RCS)
  kasaphone calls [--since 3d] [-n 30]                 통화 기록 — 부재중 포함
  kasaphone send --to 번호 --body 본문|- [--via rcs|sms] [--dry-run]
                                                       문자 보내기. 사용자 번호로 바로 나간다. 맥의 SMS 전달이 막혀도 RCS 는 나간다
  kasaphone call 번호 --brief 용건.txt|- [--model …] [--max-min 8]
                                                       옛 길(call.py): 맥 「iPhone 통화」+BlackHole 로 걸고 빠른 모델이 대신 통화한다

키트 통화 — 통화는 모두 나쵸 전이중 엔진(음성 서버 nacho-duplex, 떠 있어야 한다)이 듣고 말한다(2026-12-03 부터. 그 전에는 앱 안의
빠른 모델이 대답했다). 대답이 1.3초쯤이고 끼어들면 멈춘다. 이 명령을 부르는 에이전트는 통화를 지켜보다 say 로 직접 끼어든다.
kasaphone 앱이 떠 있어야 한다.
  kasaphone dial 번호 [--brief 용건|-] [--owner] [--max-min 15]
                                                       건다. 받으면 돌아온다. 용건 첫 줄이 「용건」, 아래 줄들이 「미리 아는 것」으로
                                                       엔진에 들어간다 — 줄마다 짧은 사실 하나. 받는 사람에게는 녹음 안내를 먼저
                                                       튼다. --owner 는 받는 사람이 주인 본인인 시험 통화(안내 없이 「주인 본인과 통화」).
                                                       엔진이 배운 통화는 주인과 통화·걸려 온 전화 받기라 남에게 거는 전화는 서툴다
  kasaphone hear [--wait 15]   지난번 뒤로 새로 생긴 통화 줄(상대·나·시스템). 없으면 그만큼 기다리고, 그래도 없으면 「조용함」.
                               통화가 끝나 더 줄 것이 없으면 「통화 끝남」(종료 코드 3). 상대 말 아래에 통합 귀가 붙인 것
                               (끊고 들어왔는지·화자·기분·말투·옴니가 고쳐 들은 글)도 준다
  kasaphone hint "…"           엔진에는 닿지 않는다(글 지시를 넣는 길이 아직 없다) — 통화 기록에만 남는다
  kasaphone say "…" | say -    나쵸 목소리로 직접 말한다 — 엔진이 읽어 준 소리로 나간다(엔진은 그 말을 제가 한 말로 알지 못한다)
  kasaphone keys 1             키패드를 누른다(자동 응답 — 엔진은 스스로 누르지 못한다)
  kasaphone clips [--again]    자주 하는 말(clips/phone.json — 말마다 말투를 바꾼 판 10개)을 음성 서버 관문 옆에 올려 나쵸 목소리로
                               굽는다. 대답 머리가 그 말이면 관문이 만들지 않고 바로 튼다. 고친 글만 새로 굽는다(--again 은 다)
  kasaphone hangup             바로 끊는다. 엔진은 스스로 끊지 못한다(상대가 끊거나 시간 한도). 기록은
                               ~/.local/share/kasaphone/calls 의 .md, 녹음은 그 옆 같은 이름의 .wav(왼쪽 상대·오른쪽 우리, 16kHz)

걸려 오는 전화 — 켜 두면 앱이 두 번째 울림쯤 받아 「AI 비서가 대신 받았다」는 인사를 하고 전이중 엔진이 이어 받는다.
wait-call 로 지켜보는 세션이 있을 때만 받는다 — 엔진은 세션이 아는 사정을 모른다.
꺼 두어도 기다리는 세션이 있으면 키트 앞판을 짧게 눌러 받는다.
  kasaphone answer on [--brief 메모|-] | answer off
  kasaphone wait-call [--wait 3600]   받은 전화가 이어지면 돌아온다 — 바로 hear 로 지켜본다.
                                      받기 전에 끊긴 전화면 「안 받고 끊김」(종료 코드 4), 시간이 다 되면 종료 코드 5

문자가 안 보이면 아이폰 설정 > 앱 > 메시지 > 문자 메시지 전달에서 이 맥이 켜져 있는지, 맥 메시지 앱이 켜져 있는지 본다.
"""
import argparse
import json
import os
import re
import sqlite3
import subprocess
import sys
import time
import urllib.error
import urllib.request
from pathlib import Path

CHAT = Path.home() / "Library/Messages/chat.db"
CALLS = Path.home() / "Library/Application Support/CallHistoryDB/CallHistory.storedata"
SENT = Path.home() / ".local/share/kasaphone/sent.jsonl"
APPLE_EPOCH = 978307200
CONTROL = "http://127.0.0.1:8798"  # 앱의 control.dart


def ro(path):
    return sqlite3.connect(f"file:{path}?mode=ro", uri=True)


def since_ts(s):
    m = re.fullmatch(r"(\d+)([mhd])", s)
    if not m:
        sys.exit(f"--since 는 30m·6h·3d 꼴: {s}")
    return time.time() - int(m[1]) * {"m": 60, "h": 3600, "d": 86400}[m[2]]


def digits(n):
    """국내 번호를 +82 꼴과 0 꼴 어느 쪽으로 저장돼 있어도 같게 비교한다."""
    d = re.sub(r"\D", "", n or "")
    if not ((n or "").lstrip().startswith("+82") or (d.startswith("82") and len(d) >= 10)):
        return d
    rest = d[2:]
    # 1588·1661 같은 대표번호(8자리)는 0 을 붙이지 않는다
    return rest if len(rest) == 8 and rest.startswith("1") else "0" + rest


def body(text, ab):
    # 최근 macOS 는 본문을 text 대신 attributedBody(typedstream)에만 넣는다
    if text:
        return text
    if not ab:
        return ""
    b = bytes(ab)
    i = b.find(b"NSString")
    if i < 0:
        return ""
    s = b[i + 8:]
    s = s[s.find(b"+") + 1:]
    n, s = s[0], s[1:]
    if n == 0x81:
        n, s = int.from_bytes(s[:2], "little"), s[2:]
    elif n == 0x82:
        n, s = int.from_bytes(s[:4], "little"), s[4:]
    return s[:n].decode("utf-8", "ignore")


def cmd_sms(a):
    q = """select m.date/1000000000+?, h.id, m.is_from_me, m.service, m.text, m.attributedBody
           from message m left join handle h on m.handle_id=h.ROWID
           where m.date/1000000000+? > ? order by m.date"""
    rows = ro(CHAT).execute(q, (APPLE_EPOCH, APPLE_EPOCH, since_ts(a.since))).fetchall()
    if a.frm:
        rows = [r for r in rows if digits(r[1]).endswith(digits(a.frm))]
    for ts, who, me, svc, text, ab in rows[-a.n:]:
        t = time.strftime("%m-%d %H:%M", time.localtime(ts))
        print(f"[{t}] {'나 →' if me else '←'} {who} ({svc})")
        print("    " + body(text, ab).replace("\n", "\n    "))
    last = ro(CHAT).execute("select max(date)/1000000000+? from message", (APPLE_EPOCH,)).fetchone()[0]
    print(f"(맥에 넘어온 마지막 문자: {time.strftime('%m-%d %H:%M', time.localtime(last))})")


def cmd_calls(a):
    q = """select ZDATE+?, ZADDRESS, ZORIGINATED, ZANSWERED, ZDURATION from ZCALLRECORD
           where ZDATE+? > ? order by ZDATE"""
    for ts, who, out, answered, dur in ro(CALLS).execute(q, (APPLE_EPOCH, APPLE_EPOCH, since_ts(a.since))).fetchall()[-a.n:]:
        t = time.strftime("%m-%d %H:%M", time.localtime(ts))
        kind = "건 전화" if out else ("받은 전화" if answered else "부재중")
        print(f"[{t}] {kind:4} {who}" + (f" · {int(dur) // 60}분 {int(dur) % 60}초" if dur else ""))


def cmd_send(a):
    text = (sys.stdin.read() if a.body == "-" else a.body).strip()
    to = digits(a.to)
    if not re.fullmatch(r"0\d{8,10}|1\d{3}\d{4}", to):
        sys.exit(f"번호가 이상하다: {a.to}")
    via = a.via.upper()
    if a.dry_run:
        print(f"dry run: {via} → {to}\n{text}")
        return
    before = ro(CHAT).execute("select max(ROWID) from message").fetchone()[0]
    script = f"""on run {{num, msg}}
      tell application "Messages"
        set s to 1st service whose service type = {via}
        send msg to participant num of s
      end tell
    end run"""
    r = subprocess.run(["osascript", "-e", script, to, text], capture_output=True, text=True)
    if r.returncode:
        sys.exit(f"보내기 실패: {r.stderr.strip()}")
    # osascript 는 넘기기만 하고 끝난다 — 실제로 나갔는지는 chat.db 의 그 줄이 말한다
    state = None
    for _ in range(30):
        time.sleep(1)
        state = ro(CHAT).execute("select is_sent, is_delivered, error from message where ROWID > ? and is_from_me=1 order by ROWID desc limit 1", (before,)).fetchone()
        if state and (state[0] or state[2]):
            break
    SENT.parent.mkdir(parents=True, exist_ok=True)
    with SENT.open("a") as f:
        f.write(json.dumps({"ts": time.strftime("%Y-%m-%dT%H:%M:%S"), "via": via, "to": to, "body": text, "state": state}, ensure_ascii=False) + "\n")
    if not state or not state[0]:
        # 메시지 앱이 실패한 SMS 를 몇 초 뒤 RCS 로 혼자 다시 보내 전달한 적이 있다 — 곧바로 다시 보내면 상대가 두 번 받는다
        sys.exit(f"아직 안 나감: {via} → {to} (error={state and state[2]}) — 메시지 앱이 RCS 로 혼자 다시 보낼 수 있다. "
                 f"다시 보내기 전에 1분 뒤 kasaphone sms --since 10m --from {to} 로 확인")
    print(f"보냄: {via} → {to}" + (" · 전달됨" if state[1] else ""))


def app(method, path, body=None, timeout=30):
    data = json.dumps(body or {}, ensure_ascii=False).encode() if method == "POST" else None
    req = urllib.request.Request(CONTROL + path, data=data, method=method, headers={"Content-Type": "application/json"})
    try:
        with urllib.request.urlopen(req, timeout=timeout) as r:
            return json.loads(r.read())
    except urllib.error.HTTPError as e:
        sys.exit(json.loads(e.read()).get("error") or str(e))
    except (urllib.error.URLError, ConnectionError):
        sys.exit("kasaphone 앱이 안 떠 있다")


def cmd_dial(a):
    brief = (sys.stdin.read() if a.brief == "-" else a.brief).strip()
    # 엔진 터널 열기와 신호 1분을 앱이 기다린다
    r = app("POST", "/dial", {"number": digits(a.num), "brief": brief, "max_min": a.max_min, "owner": a.owner}, timeout=130)
    if r["phase"] != "talking":
        sys.exit(f"통화 안 됨: {r.get('last')} — 기록 {r['log']}")
    print(f"받았다 — 대답은 나쵸 전이중 엔진이 한다. hear 로 지켜본다. 기록 {r['log']}")


def describe(it, said=""):
    """통합 귀가 그 말에 붙인 것 — 끊고 들어왔는지·화자·기분·말투·옴니가 고쳐 들은 글·둘째 귀"""
    out = []
    if it.get("kind") == "interrupt":
        out.append("나쵸 말을 끊고 들어온 말")
    if it.get("speaker") is not None:
        out.append(f"화자 {it['speaker']}")
    if it.get("mood"):
        p = it.get("p")
        out.append(f"기분 {it['mood']}" + (f"({p:.2f})" if isinstance(p, (int, float)) else ""))
    if it.get("tone"):
        out.append(f"말투 {it['tone']}")
    for key, label in (("fixed", "옴니가 고쳐 들은 글"), ("second", "둘째 귀")):
        if it.get(key) and it[key] != (it.get("text") or said):
            out.append(f"{label} 「{it[key]}」")
    return " · ".join(out)


def cmd_hear(a):
    r = app("GET", f"/hear?wait={a.wait}", timeout=a.wait + 30)
    if r["ended"]:
        print("통화 끝남")
        sys.exit(3)
    if not r["lines"]:
        print("조용함")
    for l in r["lines"]:
        who = {"hint": "지시", "owner": "사용자(직접)", "typed": "사용자(채팅)"}.get(l.get("tag")) or {"them": "상대", "me": "나", "system": "시스템"}[l["who"]]
        it = l.get("about") or {}
        lag = f" (말 끝→받아쓰기 {it['lag_ms']}ms)" if it.get("lag_ms") is not None else ""
        print(f"[{l['at']}] {who}: {l['text']}{lag}")
        if l["who"] == "them" or l.get("tag") == "update":
            if bits := describe(it, l["text"]):
                print(f"    {bits}")


def cmd_hint(a):
    text = (sys.stdin.read() if a.text == "-" else a.text).strip()
    app("POST", "/hint", {"text": text, "now": a.now})
    print("일러 뒀다" + (" — 바로 말한다" if a.now else " — 다음 대답부터"))


def cmd_say(a):
    text = (sys.stdin.read() if a.text == "-" else a.text).strip()
    r = app("POST", "/say", {"text": text}, timeout=180)
    first = f" (첫 소리 {r['first_audio_ms']}ms)" if r.get("first_audio_ms") is not None else ""
    if r["status"] == "cut":
        first += f"\n  들린 데까지(어림): {r.get('said') or '(거의 못 들음)'}\n  못 한 말: {r.get('unsaid') or '(없음)'}"
    print({"done": "다 말함", "cut": f"끊김: {r.get('heard')}", "queued": "다음 차례에 말한다"}[r["status"]] + first)


def cmd_keys(a):
    app("POST", "/keys", {"digits": a.digits})
    print(f"눌렀다: {a.digits}")


def cmd_hangup(a):
    r = app("POST", "/hangup", timeout=20)
    print(f"끊었다 — 기록 {r['log']}" + (f" · 녹음 {r['log'][:-3]}.wav" if r.get("log") else ""))


def cmd_answer(a):
    brief = (sys.stdin.read() if a.brief == "-" else a.brief).strip()
    r = app("POST", "/answering", {"on": a.state == "on", "brief": brief}, timeout=60)
    print(f"받기 {'켬' if r['answering'] else '끔'} · 전이중 엔진 {r['engine']}")


def cmd_wait_call(a):
    until = time.time() + a.wait
    while time.time() < until:
        try:
            r = app("GET", f"/incoming?wait={min(50, until - time.time()):.0f}", timeout=80)
        except TimeoutError:
            # 키트가 빠지는 순간 앱이 잠깐 멎어 응답이 80초 넘게 안 온 적이 있다 — 기다리기를 접지 않는다
            continue
        if r["phase"] is None:
            continue
        who = f"{r['name']} ({r['number']})" if r.get("name") else (r["number"] or "번호 없음")
        if r["phase"] != "talking":
            print(f"안 받고 끊김: {who} — 기록 {r['log']}")
            sys.exit(4)
        print(f"받았다: {who} — 인사는 앱이, 대답은 나쵸 전이중 엔진이 한다. hear 로 지켜본다. 기록 {r['log']}")
        return
    sys.exit(5)


def cmd_clips(a):
    host = os.getenv("KASAPHONE_VOICE_HOST", "").strip() or "voice-server"
    src = Path(__file__).with_name("clips") / "phone.json"
    with open(src, "rb") as f:
        subprocess.run(["ssh", host, "mkdir -p kasavoice/clips && cat > kasavoice/clips/phone.json"], stdin=f, check=True)
    r = subprocess.run(["ssh", host, "cd kasavoice && venv/bin/python bake.py phone" + (" --again" if a.again else "")])
    sys.exit(r.returncode)


def cmd_call(a):
    import call
    brief = (sys.stdin.read() if a.brief == "-" else Path(a.brief).read_text()).strip()
    call.run(digits(a.num), brief, a.model, a.max_min)


def main():
    ap = argparse.ArgumentParser(prog="kasaphone", description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = ap.add_subparsers(dest="cmd", required=True)
    p = sub.add_parser("sms")
    p.add_argument("--since", default="3d")
    p.add_argument("--from", dest="frm")
    p.add_argument("-n", type=int, default=30)
    p = sub.add_parser("calls")
    p.add_argument("--since", default="3d")
    p.add_argument("-n", type=int, default=30)
    p = sub.add_parser("send")
    p.add_argument("--to", required=True)
    p.add_argument("--body", required=True)
    p.add_argument("--via", choices=["rcs", "sms"], default="rcs")
    p.add_argument("--dry-run", action="store_true")
    p = sub.add_parser("dial")
    p.add_argument("num")
    p.add_argument("--brief", default="")
    p.add_argument("--max-min", type=float, default=15)
    p.add_argument("--owner", action="store_true")
    p = sub.add_parser("hear")
    p.add_argument("--wait", type=float, default=15)
    p = sub.add_parser("say")
    p.add_argument("text")
    p = sub.add_parser("hint")
    p.add_argument("text")
    p.add_argument("--now", action="store_true")
    p = sub.add_parser("keys")
    p.add_argument("digits")
    sub.add_parser("hangup")
    p = sub.add_parser("answer")
    p.add_argument("state", choices=["on", "off"])
    p.add_argument("--brief", default="")
    p = sub.add_parser("wait-call")
    p.add_argument("--wait", type=float, default=3600)
    p = sub.add_parser("clips")
    p.add_argument("--again", action="store_true")
    p = sub.add_parser("call")
    p.add_argument("num")
    p.add_argument("--brief", required=True)
    p.add_argument("--model", default="deepseek/deepseek-v4.1-flash-ultrafast")
    p.add_argument("--max-min", type=float, default=8)
    a = ap.parse_args()
    {"sms": cmd_sms, "calls": cmd_calls, "send": cmd_send, "call": cmd_call, "dial": cmd_dial, "hear": cmd_hear,
     "say": cmd_say, "hint": cmd_hint, "clips": cmd_clips, "keys": cmd_keys, "hangup": cmd_hangup, "answer": cmd_answer, "wait-call": cmd_wait_call}[a.cmd](a)


if __name__ == "__main__":
    main()
