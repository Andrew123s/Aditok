import 'dart:convert';

import 'store.dart';

/// The course that comes with the app. Built by `aditok-content` in the backend.
class Course {
  factory Course.read(String text) => Course._(jsonDecode(text) as Row);

  Course._(Row j)
    : id = j['id'],
      languageCode = j['language_code'],
      name = j['name'],
      items = {for (final x in j['items']) x['id'] as String: Item._(x)},
      units = [for (final (n, x) in (j['units'] as List).indexed) CourseUnit._(n, x)],
      scenes = [for (final x in j['scenes']) (x as Map).cast<String, String>()];

  final String id, languageCode, name;
  final Map<String, Item> items;
  final List<CourseUnit> units;
  final List<Map<String, String>> scenes;

  late final lessons = [for (final unit in units) ...unit.lessons];
  late final activities = [for (final lesson in lessons) ...lesson.activities];
  late final byVersion = {for (final a in activities) a.versionId: a};
  late final byId = {for (final a in activities) a.id: a};
  late final grammar = {
    for (final item in items.values)
      if (item.kind == 'grammar') item.name: item.id,
  };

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
      sceneKey = j['scene_key'] {
    lessons = [for (final x in j['lessons']) CourseLesson._(this, x)];
  }

  final int position;
  final String id, cefr, title, example;
  final String? writingTask, sceneKey;
  late final List<CourseLesson> lessons;

  Row get shown => {
    'id': id,
    'cefr': cefr,
    'title': title,
    'example': example,
    'writing_task': writingTask,
    'scene_key': sceneKey,
  };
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

const _hidden = {'answer', 'hint', 'order_hint', 'praise', 'focus', 'gap', 'speech'};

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
      if (body.containsKey('speech')) 'sound': true,
    },
  };
}
