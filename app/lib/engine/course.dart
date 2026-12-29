import 'dart:convert';
import 'dart:isolate';

import 'package:uuid/uuid.dart';

import 'store.dart';
import 'tongue.dart';

/// A course on the shelf: enough to choose it without opening it.
class CourseInfo {
  CourseInfo(Row j)
    : id = j['id'],
      languageCode = j['language_code'],
      name = j['name'],
      ownName = j['own_name'],
      taughtIn = j['taught_in'],
      taughtInName = j['taught_in_name'],
      taughtInOwn = j['taught_in_own'] ?? 'English',
      articles = [...?(j['articles'] as List?)?.cast<String>()],
      levels = (j['levels'] as List).cast(),
      file = j['file'];

  final String id, languageCode, name, ownName, taughtIn, taughtInName, taughtInOwn, file;
  final List<String> levels, articles;

  static List<CourseInfo> read(String text) => [for (final x in jsonDecode(text)) CourseInfo(x)];

  Row get shown => {
    'id': id,
    'language_code': languageCode,
    'name': name,
    'own_name': ownName,
    'taught_in': taughtIn,
    'taught_in_name': taughtInName,
    'taught_in_own': taughtInOwn,
    'articles': articles,
    'levels': levels,
  };
}

/// One course that comes with the app. Built by `aditok-courses` in the backend.
class Course {
  factory Course.read(String text) => Course._(_whole(jsonDecode(text) as Row));

  /// Reads a course file. Some hold only what differs from another course, which is read first.
  ///
  /// A file has up to ten megabytes, so the work is done aside. Otherwise the screen would stand
  /// still for as long as it takes.
  static Future<Course> open(String file, Future<String> Function(String file) read) async {
    final text = await read(file);
    final like = _like.firstMatch(text)?[1];
    return _aside(text, like == null ? null : await read(like));
  }

  static final _like = RegExp(r'^\s*\{\s*"like":\s*"([^"]+)"');

  /// How the work is done aside. Widget tests cannot wait for that and do it at once.
  static Future<Course> Function(Course Function() work) aside = Isolate.run;

  static Future<Course> _aside(String text, String? like) => aside(() {
    final j = jsonDecode(text) as Row;
    return Course._(_whole(like == null ? j : _changed(jsonDecode(like), j['change']) as Row));
  });

  /// A list holds a new value. A map holds what changes in some places of an object or a list.
  static Object? _changed(Object? old, Object? change) {
    if (change is List) return change.single;
    for (final MapEntry(:key, :value) in (change as Map<String, dynamic>).entries) {
      if (old is List) {
        old[int.parse(key)] = _changed(old[int.parse(key)], value);
      } else {
        (old as Map)[key] = _changed(old[key], value);
      }
    }
    return old;
  }

  /// The files leave out the ids of activities, which take much room. This works them out again,
  /// always the same ones, because a learner's answers are stored under them.
  static Row _whole(Row j) {
    final items = [for (final x in j['items']) x['id'] as String];
    final lessons = [
      for (final unit in j['units']) ...unit['lessons'],
      for (final mock in j['mocks'] ?? const []) ...mock['parts'],
    ];
    for (final lesson in lessons) {
      if (j['language_code'] == 'ar') {
        _apart(lesson, const ['title']);
        _apart(lesson['intro'], const ['title', 'text']);
      }
      for (final a in lesson['activities']) {
        if (j['language_code'] == 'ar') _apart(a['body'], const ['hint', 'praise', 'order_hint']);
        if (a['id'] != null) continue;
        final id = _idOf('${lesson['id']}/${a['key']}');
        a['id'] = id;
        a['version_id'] = _idOf('$id/1');
        a['items'] = [for (final n in a['items']) items[n]];
      }
    }
    return j;
  }

  /// Arabic words in an English line are each set apart with invisible marks. Without them a
  /// screen reads "قام, نام" from the right as one piece, and the words change places.
  static void _apart(Row row, List<String> names) {
    for (final name in names) {
      if (row[name] case final String text) {
        row[name] = text.replaceAllMapped(_arabic, (m) => '\u2068${m[0]}\u2069');
      }
    }
  }

  static final _arabic = RegExp(r'[\u0621-\u06ff]+(?:[ .]+[\u0621-\u06ff]+)*');

  static String _idOf(String name) => const Uuid().v5(Namespace.url.value, 'aditok/$name');

  Course._(Row j)
    : id = j['id'],
      tongue = Tongue(j['language_code'], j['name']),
      base = j['taught_in_name'] ?? 'English',
      articles = (j['articles'] as List? ?? const []).cast(),
      items = {for (final x in j['items']) x['id'] as String: Item._(x)},
      units = [for (final (n, x) in (j['units'] as List).indexed) CourseUnit._(n, x)],
      scenes = [for (final x in j['scenes']) (x as Map).cast<String, String>()] {
    mocks = [for (final x in j['mocks'] ?? const []) MockExam._(x)];
    for (final mock in mocks) {
      mock.parts.expand((x) => x.activities).forEach(_know);
    }
  }

  final String id;
  final Tongue tongue;

  /// The language that meanings are given in.
  final String base;
  final List<String> articles;
  final Map<String, Item> items;
  final List<CourseUnit> units;
  final List<Map<String, String>> scenes;

  /// Whole exams to practise with. Their questions are in no lesson.
  late final List<MockExam> mocks;

  String get name => tongue.name;

  late final levels = [
    ...{for (final unit in units) unit.cefr},
  ];
  late final lessons = [for (final unit in units) ...unit.lessons];
  late final activities = [for (final lesson in lessons) ...lesson.activities];
  late final byVersion = {for (final a in activities) a.versionId: a};
  late final byId = {for (final a in activities) a.id: a};
  late final grammar = {
    for (final item in items.values)
      if (item.kind == 'grammar') item.name: item.id,
  };

  /// Lessons made later for one learner. They count for no level.
  final _added = <CourseLesson>[];

  void add(Row lesson, CourseUnit unit) {
    final made = CourseLesson._(unit, lesson);
    _added.add(made);
    made.activities.forEach(_know);
  }

  void _know(Activity a) {
    byVersion[a.versionId] = a;
    byId[a.id] = a;
  }

  CourseLesson? lesson(String id) =>
      lessons.where((x) => x.id == id).firstOrNull ?? _added.where((x) => x.id == id).firstOrNull;

  Map<String, String>? scene(String key) => scenes.where((s) => s['key'] == key).firstOrNull;
}

class Item {
  Item._(Row j) : id = j['id'], kind = j['kind'], name = j['name'], detail = j['detail'];

  final String id, kind, name;
  final Row detail;
}

class CourseUnit {
  CourseUnit._(this.position, Row j)
    : id = j['id'],
      cefr = j['cefr'],
      title = j['title'],
      example = j['example'],
      writingTask = j['writing_task'],
      sceneKey = j['scene_key'],
      culture = j['culture'] {
    lessons = [for (final x in j['lessons']) CourseLesson._(this, x)];
  }

  final int position;
  final String id, cefr, title, example;
  final String? writingTask, sceneKey, culture;
  late final List<CourseLesson> lessons;

  Row get shown => {
    'id': id,
    'cefr': cefr,
    'title': title,
    'example': example,
    'writing_task': writingTask,
    'scene_key': sceneKey,
    'culture': ?culture,
  };
}

/// A practice exam in the shape of a real one, with texts of its own.
class MockExam {
  MockExam._(Row j)
    : id = j['id'],
      cefr = j['cefr'],
      name = j['name'],
      note = j['note'] ?? '',
      tasks = (j['tasks'] as List).cast() {
    final unit = CourseUnit._(0, {...j, 'title': name, 'example': '', 'lessons': const []});
    parts = [for (final x in j['parts']) CourseLesson._(unit, x)];
  }

  final String id, cefr, name;

  /// How it differs from the real one. Empty when it is as long and has the same parts.
  final String note;
  late final List<CourseLesson> parts;

  /// What to write and to say: kind, title, amount in words or minutes, and text.
  final List<Row> tasks;
}

class CourseLesson {
  CourseLesson._(this.unit, Row j)
    : id = j['id'],
      title = j['title'],
      minutes = j['minutes'],
      intro = j['intro'] {
    activities = [for (final x in j['activities']) Activity._(this, x)];
  }

  final CourseUnit unit;
  final String id, title;
  final int minutes;
  final Row intro;
  late final List<Activity> activities;

  bool finished(Set<String> solved) => activities.every((a) => solved.contains(a.id));
}

/// A text in sentences. Very short ones stay with the next, because they sound better together.
List<String> inSentences(String text) {
  final out = <String>[];
  var held = '';
  for (final piece in text.trim().split(RegExp(r'(?<=[.!?…؟।])\s+|(?<=[。！？])\s*'))) {
    held = held.isEmpty ? piece : '$held $piece';
    if (held.length < 12) continue;
    out.add(held);
    held = '';
  }
  if (held.isNotEmpty) out.isEmpty ? out.add(held) : out.last += ' $held';
  return out;
}

const _hidden = {'answer', 'hint', 'order_hint', 'praise', 'focus', 'gap', 'speech', 'spelled'};

class Activity {
  Activity._(this.lesson, Row j)
    : id = j['id'],
      versionId = j['version_id'],
      kind = j['kind'],
      skill = j['skill'],
      items = (j['items'] as List).cast(),
      body = j['body'];

  final CourseLesson lesson;
  final String id, versionId, kind, skill;
  final List<String> items;
  final Row body;

  /// What the screens may see: no answers, and of something to hear only that there is a sound.
  Row get shown => {
    'id': id,
    'version_id': versionId,
    'kind': kind,
    'body': {
      for (final MapEntry(:key, :value) in body.entries)
        if (!_hidden.contains(key)) key: value,
      if (body['speech'] case final String text) ...{
        'sound': true,
        'sounds': inSentences(text).length,
      },
    },
  };
}
