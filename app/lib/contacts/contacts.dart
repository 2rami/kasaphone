import 'dart:convert';
import 'dart:io';

import 'package:sqlite3/sqlite3.dart';

import '../config.dart';
import '../sms/sms.dart' show digits;

class Contact {
  final String name;
  final List<String> numbers; // 숫자만, +82 는 0 으로
  Contact(this.name, this.numbers);

  Map<String, dynamic> toJson() => {'name': name, 'numbers': numbers};
  factory Contact.fromJson(Map<String, dynamic> j) => Contact(j['name'] as String, (j['numbers'] as List).cast<String>());
}

/// 이름 ↔ 번호. 폰에서(키트 PBAP) 받은 것과 맥 연락처 앱 것을 합쳐 기기에 남겨 둔다 — 키트를 안 꽂은 날에도 이름이 보이게.
class ContactBook {
  final Map<String, Contact> _byKey = {};
  final Map<String, String> _nameOf = {};

  File get _file => File('${Config.dataDir.path}${Platform.pathSeparator}contacts.json');

  int get length => _byKey.length;
  Iterable<Contact> get all => _byKey.values;

  void load() {
    if (!_file.existsSync()) return;
    for (final j in (jsonDecode(_file.readAsStringSync()) as List)) {
      _add(Contact.fromJson(j as Map<String, dynamic>));
    }
  }

  void save() => _file.writeAsStringSync(jsonEncode([for (final c in _byKey.values) c.toJson()]));

  void _add(Contact c) {
    if (c.name.trim().isEmpty || c.numbers.isEmpty) return;
    final key = c.name.trim();
    final old = _byKey[key];
    final nums = {...?old?.numbers, ...c.numbers}.toList();
    _byKey[key] = Contact(key, nums);
    for (final n in nums) {
      _nameOf[n] = key;
    }
  }

  /// 번호로 이름. 국번 붙임 차이로 안 맞으면 뒤 8자리로 한 번 더 본다
  String? nameOf(String number) {
    final d = digits(number);
    if (d.isEmpty) return null;
    final hit = _nameOf[d];
    if (hit != null || d.length < 8) return hit;
    final tail = d.substring(d.length - 8);
    for (final e in _nameOf.entries) {
      if (e.key.length >= 8 && e.key.endsWith(tail)) return e.value;
    }
    return null;
  }

  /// 이름이나 번호 일부로 찾기 — 초성 검색까지는 아직
  List<(String, String)> search(String q, {int limit = 8}) {
    final s = q.trim();
    if (s.isEmpty) return [];
    final dq = digits(s);
    final out = <(String, String)>[];
    for (final c in _byKey.values) {
      final byName = c.name.contains(s);
      for (final n in c.numbers) {
        if (byName || (dq.length >= 3 && n.contains(dq))) out.add((c.name, n));
      }
      if (out.length >= limit) break;
    }
    return out;
  }

  /// PBAP 로 받은 vCard 3.0 덩이를 합친다
  int mergeVcards(String text) {
    final unfolded = text.replaceAll(RegExp(r'\r?\n[ \t]'), '');
    var count = 0;
    for (final card in unfolded.split(RegExp(r'BEGIN:VCARD', caseSensitive: false)).skip(1)) {
      String? fn, n;
      final tels = <String>[];
      for (final raw in card.split(RegExp(r'\r?\n'))) {
        final i = raw.indexOf(':');
        if (i < 0) continue;
        final key = raw.substring(0, i).toUpperCase();
        final val = raw.substring(i + 1).trim();
        if (key == 'FN' || key.startsWith('FN;')) fn = val;
        if (key == 'N' || key.startsWith('N;')) n = val.split(';').where((x) => x.isNotEmpty).join('');
        if (key == 'TEL' || key.startsWith('TEL;')) {
          final d = digits(val);
          if (d.length >= 3) tels.add(d);
        }
      }
      final name = (fn != null && fn.isNotEmpty) ? fn : n;
      if (name != null && name.isNotEmpty && tels.isNotEmpty) {
        _add(Contact(name, tels));
        count++;
      }
    }
    return count;
  }

  /// 맥 연락처 앱(아이클라우드 동기화된 것 포함). 전체 디스크 접근이 없으면 조용히 건너뛴다
  int mergeMacAddressBook() {
    if (!Platform.isMacOS) return 0;
    final base = Directory('${Config.home}/Library/Application Support/AddressBook');
    if (!base.existsSync()) return 0;
    final List<File> dbs;
    try {
      dbs = [
        File('${base.path}/AddressBook-v22.abcddb'),
        ...Directory('${base.path}/Sources').listSync().whereType<Directory>().map((d) => File('${d.path}/AddressBook-v22.abcddb')),
      ].where((f) => f.existsSync()).toList();
    } on FileSystemException {
      // 연락처 권한이 없으면 폴더 목록부터 막힌다 — 파인더에서 띄운 앱이 시작하다 여기서 죽어, 창만 까맣게 뜨고 명령 창구도 안 열렸다
      return 0;
    }
    var count = 0;
    for (final f in dbs) {
      try {
        final db = sqlite3.open(f.path, mode: OpenMode.readOnly);
        try {
          final rows = db.select('''select r.ZLASTNAME as last, r.ZFIRSTNAME as first, r.ZORGANIZATION as org, p.ZFULLNUMBER as num
              from ZABCDPHONENUMBER p join ZABCDRECORD r on p.ZOWNER = r.Z_PK''');
          for (final r in rows) {
            // 한국식으로 성+이름을 붙인다. 이름이 없으면 회사 이름
            final name = '${r['last'] ?? ''}${r['first'] ?? ''}'.trim();
            final shown = name.isNotEmpty ? name : (r['org'] as String? ?? '').trim();
            final d = digits(r['num'] as String? ?? '');
            if (shown.isNotEmpty && d.length >= 3) {
              _add(Contact(shown, [d]));
              count++;
            }
          }
        } finally {
          db.close();
        }
      } catch (_) {}
    }
    return count;
  }
}
