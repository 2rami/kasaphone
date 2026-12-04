import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../config.dart';

/// 통화 중 빠른 모델이 부르는 찾아보기 — 이 맥에 깔린 명령(kasagws·vaultvec·slackvec·exa)을 그대로 부른다. 읽기만 한다.
/// 세션(클로드 코드)이 통화를 지켜보다 찾아 일러 주면 수십 초라 상대가 이미 딴 말을 했다. 빠른 모델이 직접 부르면 한
/// 차례가 1.5~5초(글로 흉내 낸 통화, 2026-11-18).
class CallTools {
  /// 받은 전화는 누가 걸었는지 모르니 좁게 준다 — 글 시험에서 모르는 사람이 주소를 캐자 메모리부터 뒤졌다
  static const _incoming = {'free_time', 'contacts'};

  static List<Map<String, dynamic>> specs({required bool incoming}) =>
      [for (final s in _specs) if (!incoming || _incoming.contains(s.$1)) _spec(s.$1, s.$2, s.$3)];

  static Map<String, dynamic> _spec(String name, String desc, Map<String, String> params) => {
        'type': 'function',
        'function': {
          'name': name,
          'description': desc,
          'parameters': {
            'type': 'object',
            'properties': {for (final p in params.entries) p.key: {'type': 'string', 'description': p.value}},
            'required': [for (final k in params.keys) if (k != 'since') k],
          },
        },
      };

  static const _range = {'start': 'YYYY-MM-DD HH:MM', 'end': 'YYYY-MM-DD HH:MM'};
  static final _specs = <(String, String, Map<String, String>)>[
    ('free_time', '${Config.owner} 님 캘린더(회사·개인)에서 그 사이의 바쁜 시간만 본다. 일정 제목은 나오지 않는다.', _range),
    ('schedule', '${Config.owner} 님 캘린더(회사·개인)의 그 사이 일정을 제목까지 본다.', _range),
    ('contacts', '개인 연락처와 회사 디렉터리에서 사람을 이름으로 찾는다.', {'name': '이름'}),
    ('mail', '${Config.owner} 님 메일(회사·개인)을 찾는다 — 주문·예약 확인 메일 등. Gmail 검색식을 쓴다.', {'query': '예: 쿠팡 주문 newer_than:14d'}),
    ('memory', '${Config.owner} 님의 메모(주소·연락처·자주 가는 가게·지난 일 등)를 뜻으로 찾는다.', {'query': '찾을 것을 문장으로'}),
    ('slack', '회사 슬랙 공개 채널을 뜻으로 찾는다 — 회사 일정·공지·규정. 뜻으로 찾아 날짜 순이 아니니 「최근·오늘」 것은 since 를 준다.',
        {'query': '찾을 것을 문장으로', 'since': '이 날부터(YYYY-MM-DD). 기간이 상관없으면 빈 글'}),
    ('web', '웹에서 찾는다 — 거는 곳의 영업시간·주소 같은 공개 정보.', {'query': '검색어'}),
  ];

  // 파인더에서 띄우면 PATH 에 홈브루·~/.local/bin 이 없다 — 명령들이 #!/usr/bin/env python3 이라 PATH 도 넘긴다
  static Map<String, String> get _env => {
        ...Platform.environment,
        'PATH': '${Config.home}/.local/bin:/opt/homebrew/bin:/usr/local/bin:${Platform.environment['PATH'] ?? '/usr/bin:/bin'}',
      };

  static Future<String> _cmd(String name, List<String> args, {Duration limit = const Duration(seconds: 6)}) async {
    final bin = '${Config.home}/.local/bin/$name';
    try {
      final p = await Process.start(File(bin).existsSync() ? bin : name, args, environment: _env);
      unawaited(p.stderr.drain<void>());
      final out = p.stdout.transform(utf8.decoder).join();
      final code = await p.exitCode.timeout(limit, onTimeout: () {
        p.kill();
        return -1;
      });
      if (code == -1) return '(시간 초과)';
      return (await out).trim();
    } catch (e) {
      return '(실패: $e)';
    }
  }

  static final _accounts = {
    if (Config.setting('KASAPHONE_WORK_EMAIL') case final String email) '회사': ('work', email),
    if (Config.setting('KASAPHONE_PERSONAL_EMAIL') case final String email) '개인': ('personal', email),
  };

  /// 도구 하나를 부르고 결과 글(1500자 안쪽)
  static Future<String> run(String name, Map<String, dynamic> a) async {
    String s(String k) => (a[k] ?? '').toString();
    Future<String> both(Future<String> Function(String acct, String mail) f) async {
      final outs = await Future.wait([for (final e in _accounts.entries) f(e.value.$1, e.value.$2).then((o) => '[${e.key}] $o')]);
      return outs.join('\n');
    }

    final out = switch (name) {
      'free_time' => await both((acct, mail) async {
          final o = await _cmd('kasagws', ['cal', 'free', '-a', acct, mail, '--from', s('start'), '--to', s('end')]);
          return o.split('\n').where((l) => l.startsWith(mail)).map((l) => l.substring(mail.length + 1).trim()).join(' ');
        }),
      'schedule' => await both((acct, _) => _cmd('kasagws', ['cal', 'events', '-a', acct, '--from', s('start'), '--to', s('end')])),
      // 머리 줄 끝의 계정 주소를 찾은 사람의 메일로 읽어 「메일 주소만 두 개 보입니다」고 한 적이 있다
      'contacts' => await both((acct, mail) async => (await _cmd('kasagws', ['people', 'find', '-a', acct, s('name')])).replaceFirst(' · $mail', '')),
      'mail' => await both((acct, _) => _cmd('kasagws', ['mail', 'search', '-a', acct, s('query'), '-n', '3'])),
      'memory' => _vec(await _cmd('vaultvec', [s('query'), '-n', '3', '--json']),
          (r) => [for (final x in (r['snippets'] as List? ?? []).take(2)) '[${r['path']}] ${_cut((x as Map)['text'], 500)}']),
      'slack' => _vec(
          await _cmd('slackvec', [
            s('query'), '--kind', 'public', '--no-judge', '-n', '3', '--json',
            if (RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(s('since'))) ...['--since', s('since')],
          ]),
          (r) => ['[${r['channel']} ${r['time']} ${r['user']}] ${_cut(r['text'], 400)}']),
      'web' => await _cmd('exa', [s('query'), '--n', '2']),
      _ => '(없는 도구)',
    };
    return _cut(out.isEmpty ? '(없음)' : out, 1500);
  }

  static final _slackTeam = Config.setting('KASAPHONE_SLACK_WORKSPACE');

  /// 프로필에 저장한 연락처를 이름으로 찾는다.
  /// `slack`(공개 채널 글 뜻 찾기)만 있을 때는 「슬랙에서 ○○님 번호 찾아봐」에 늘 「안 나온다」고 했다.
  /// 걸 곳을 정하는 대화창만 쓴다 — 통화 중인 모델에 주면 상대에게 남의 번호를 읽어 줄 수 있다
  static Future<String> slackPeople(String name) async {
    final team = _slackTeam;
    if (team == null) return '(슬랙 워크스페이스 설정이 없음)';
    try {
      final got = jsonDecode(await _cmd('kasaslk', ['api', 'users.list', 'limit=1000', '-w', team])) as Map;
      return pickPeople(got['members'] as List, name);
    } catch (_) {
      return '(슬랙 프로필을 못 읽음)';
    }
  }

  /// users.list 의 사람들 가운데 이름이 맞는 사람 — 한 줄에 이름들 · 직함 · 번호
  static String pickPeople(List members, String name) {
    String plain(Object? t) => '${t ?? ''}'.toLowerCase().replaceAll(RegExp(r'[^0-9a-z가-힣]'), '');
    final q = plain(name.trim().replaceAll(RegExp(r'(님|씨)$'), ''));
    if (q.isEmpty) return '(없음)';
    final hits = <String>[];
    for (final m in members.cast<Map>()) {
      if (m['deleted'] == true || m['is_bot'] == true) continue;
      final p = m['profile'] as Map? ?? const {};
      // 성과 이름을 서양 순서로 적은 사람이 많다(「테스트 가」) — 성+이름으로도 맞춰 본다
      final names = [p['real_name'], p['display_name'], '${p['last_name'] ?? ''}${p['first_name'] ?? ''}'];
      if (!names.any((n) => plain(n).contains(q))) continue;
      final shown = {for (final n in names.take(2)) if ('${n ?? ''}'.trim().isNotEmpty) '$n'.trim()}.join(' / ');
      final title = '${p['title'] ?? ''}'.trim();
      final phone = _domestic('${p['phone'] ?? ''}');
      hits.add('$shown${title.isEmpty ? '' : ' · $title'} · ${phone.isEmpty ? '번호 안 적음' : phone}');
      if (hits.length >= 6) break;
    }
    if (hits.isEmpty) return '(없음)';
    // 둘이 나왔는데 폰 연락처에도 있는 한 사람만 골라 「이 번호로 걸까요」 한 적이 있다
    return hits.length == 1 ? hits.first : '${hits.length}명이 맞는다 — 고르지 말고 누구인지 되묻는다\n${hits.join('\n')}';
  }

  /// 프로필 번호는 꼴이 제각각이다(+82-10-…, 82 10 …, +82-(0)10-…) — 걸 수 있게 국내 꼴 숫자로. 다른 나라 번호는 적힌 대로
  static String _domestic(String raw) {
    final d = raw.replaceAll(RegExp(r'\D'), '');
    if (d.startsWith('82') && d.length >= 11) return '0${d.substring(2).replaceFirst(RegExp(r'^0'), '')}';
    return d.startsWith('0') ? d : raw.trim();
  }

  static String _vec(String json, List<String> Function(Map r) show) {
    try {
      final rs = (jsonDecode(json) as Map)['results'] as List;
      return rs.isEmpty ? '(못 찾음)' : [for (final r in rs) ...show(r as Map)].join('\n');
    } catch (_) {
      return '(못 찾음)';
    }
  }

  static String _cut(Object? t, int n) {
    final s = (t ?? '').toString().replaceAll(RegExp(r'\s*\n\s*\n\s*'), '\n');
    return s.length <= n ? s : '${s.substring(0, n)}…';
  }

  /// 뜻 찾기 둘은 한동안 안 쓰면 첫 부름이 3~5초 걸린다(slackvec 실측) — 통화가 열릴 때 한 번 불러 데워 둔다
  static void warm({required bool incoming}) {
    if (incoming) return;
    unawaited(_cmd('slackvec', ['연결 확인', '--kind', 'public', '--no-judge', '-n', '1', '--json']));
    unawaited(_cmd('vaultvec', ['연결 확인', '-n', '1', '--json']));
  }
}
