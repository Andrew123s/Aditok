import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

typedef Json = Map<String, dynamic>;

/// A failure with words the learner can act on.
class ApiException implements Exception {
  const ApiException(this.code, this.message);

  static const offline = ApiException(
    'offline',
    'Aditok cannot reach its server. Check your connection and try again.',
  );

  final String code, message;

  bool get signedOut => code == 'sign_in_required' || code == 'no_profile';

  @override
  String toString() => message;
}

/// What the app shows for each known problem. The server's own wording is for developers.
const _wording = {
  'sign_in_required': 'Please sign in again.',
  'no_profile': 'This account no longer exists.',
  'not_enrolled': 'Choose a course first.',
  'activity_not_found': 'This exercise has changed. Go back and open the lesson again.',
  'lesson_not_found': 'This lesson is not available any more.',
};

class Api {
  Api(this.base, this._client);

  final Uri base;
  final http.Client _client;
  String? token;

  Future<dynamic> call(String method, String path, [Object? body]) async {
    final request = http.Request(method, base.resolve('/v1$path'))
      ..headers['accept'] = 'application/json';
    if (token != null) request.headers['authorization'] = 'Bearer $token';
    if (body != null) {
      request.headers['content-type'] = 'application/json';
      request.body = jsonEncode(body);
    }
    final http.Response reply;
    try {
      reply = await http.Response.fromStream(await _client.send(request))
          .timeout(const Duration(seconds: 20));
    } on Exception {
      throw ApiException.offline;
    }
    final data = _decode(reply);
    if (reply.statusCode < 400) return data;
    final code = data is Json ? '${data['code']}' : 'server_error';
    throw ApiException(code, _wording[code] ?? 'Something went wrong. Please try again.');
  }

  dynamic _decode(http.Response reply) {
    if (reply.bodyBytes.isEmpty) return null;
    try {
      return jsonDecode(utf8.decode(reply.bodyBytes));
    } on FormatException {
      return null;
    }
  }
}

class Missed {
  Missed(Json j)
    : activityId = j['activity_id'],
      lessonId = j['lesson_id'],
      minutes = j['minutes'],
      before = j['before'],
      after = j['after'],
      timesThisWeek = j['times_this_week'];

  final String activityId, lessonId, before, after;
  final int minutes, timesThisWeek;
}

class NextLesson {
  NextLesson(Json j)
    : id = j['id'],
      title = j['title'],
      minutes = j['minutes'],
      exercisesLeft = j['exercises_left'];

  final String id, title;
  final int minutes, exercisesLeft;
}

class HomeData {
  HomeData(Json j)
    : missed = j['missed'] == null ? null : Missed(j['missed']),
      next = j['next_lesson'] == null ? null : NextLesson(j['next_lesson']),
      lessonsDone = j['lessons_done'],
      lessonsTotal = j['lessons_total'];

  final Missed? missed;
  final NextLesson? next;
  final int lessonsDone, lessonsTotal;
}

class LessonLink {
  LessonLink(Json j) : id = j['id'], title = j['title'], minutes = j['minutes'], done = j['done'];

  final String id, title;
  final int minutes;
  final bool done;
}

class Unit {
  Unit(Json j)
    : title = j['title'],
      example = j['example'],
      cefr = j['cefr'],
      state = j['state'],
      lessons = [for (final x in j['lessons']) LessonLink(x)];

  final String title, example, cefr, state;
  final List<LessonLink> lessons;
}

class Exercise {
  Exercise(Json j)
    : id = j['id'],
      versionId = j['version_id'],
      kind = j['kind'],
      done = j['done'],
      prompt = j['body']['prompt'],
      words = [...?j['body']['tiles'], ...?j['body']['options']],
      before = j['body']['before'] ?? '',
      after = j['body']['after'] ?? '',
      word = j['body']['word']?['text'],
      ipa = j['body']['word']?['ipa'];

  final String id, versionId, kind, prompt, before, after;
  final String? word, ipa;
  final List<String> words;
  final bool done;
}

class Lesson {
  Lesson(Json j)
    : title = j['title'],
      unitTitle = j['unit_title'],
      exercises = [for (final x in j['activities']) Exercise(x)];

  final String title, unitTitle;
  final List<Exercise> exercises;
}

class Marked {
  Marked(Json j) : correct = j['outcome'] == 'correct', message = j['message'];

  final bool correct;
  final String message;
}
