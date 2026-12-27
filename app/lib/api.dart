import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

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
  'mara_unavailable':
      'Mara cannot answer now. The free AI service may have reached its limit, or there is no '
      'internet. Try again in a few minutes.',
  'cannot_hear': 'Aditok could not listen this time. You can type instead.',
  'no_voice': "Mara's voice is not installed on this server.",
  'conversation_not_found': 'This conversation is over.',
  'bad_picture': 'Use a JPEG or PNG photo of at most 3 MB.',
  'too_long': 'That recording is too long. Try a shorter answer.',
  'key_refused': 'The service did not accept this key. Copy it again and check that it is whole.',
  'no_internet': 'The service did not answer. Check your internet connection.',
  'only_here': 'Keys can be changed on the computer itself only.',
};

class Api {
  Api(this._client);

  late Uri base;
  final http.Client _client;
  String? token;

  Future<dynamic> call(String method, String path, [Object? body]) async {
    final request = http.Request(method, _address(path));
    if (body != null) {
      request.headers['content-type'] = 'application/json';
      request.body = jsonEncode(body);
    }
    try {
      return _read(await _send(request));
    } on ApiException catch (error) {
      // A kept connection can close just as it is used again. Reading twice does no harm.
      if (method != 'GET' || error.code != 'offline') rethrow;
      return _read(await _send(_copy(request)));
    }
  }

  http.Request _copy(http.Request request) => http.Request(request.method, request.url);

  /// Sends a recording or a photo with its details.
  Future<dynamic> upload(
    String path, {
    Map<String, String> fields = const {},
    String? name,
    Uint8List? file,
  }) async {
    final request = http.MultipartRequest('POST', _address(path))..fields.addAll(fields);
    if (name != null && file != null) {
      request.files.add(http.MultipartFile.fromBytes(name, file, filename: name));
    }
    return _read(await _send(request));
  }

  Future<Uint8List> bytes(String path) async {
    final reply = await _send(http.Request('GET', _address(path)));
    if (reply.statusCode >= 400) _read(reply);
    return reply.bodyBytes;
  }

  Uri _address(String path) => base.resolve('/v1$path');

  Future<http.Response> _send(http.BaseRequest request) async {
    request.headers['accept'] = 'application/json';
    if (token != null) request.headers['authorization'] = 'Bearer $token';
    try {
      return await http.Response.fromStream(await _client.send(request))
          .timeout(const Duration(seconds: 60));
    } on Exception {
      throw ApiException.offline;
    }
  }

  dynamic _read(http.Response reply) {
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

class Today {
  Today(Json j)
    : minutes = j['minutes_today'],
      goal = j['minutes_goal'],
      streak = j['streak'],
      xp = j['xp'];

  final int minutes, goal, streak, xp;
}

class HomeData {
  HomeData(Json j)
    : today = Today(j['today']),
      wordsDue = j['words_due'],
      weak = [for (final x in j['weak']) x['name']],
      missed = j['missed'] == null ? null : Missed(j['missed']),
      next = j['next_lesson'] == null ? null : NextLesson(j['next_lesson']),
      lessonsDone = j['lessons_done'],
      lessonsTotal = j['lessons_total'];

  final Today today;
  final int wordsDue;
  final List<String> weak;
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
      scene = j['scene_key'] ?? '',
      writingTask = j['writing_task'] ?? '',
      lessons = [for (final x in j['lessons']) LessonLink(x)];

  final String title, example, cefr, state, scene, writingTask;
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
      title = j['body']['title'] ?? '',
      text = j['body']['text'] ?? '',
      picture = j['body']['picture'] ?? '',
      sound = j['body']['sound'] ?? false,
      word = j['body']['word']?['text'],
      ipa = j['body']['word']?['ipa'];

  final String id, versionId, kind, prompt, before, after, title, text, picture;
  final String? word, ipa;
  final List<String> words;
  final bool done, sound;

  bool get builds => kind == 'build';
  bool get typed => kind == 'type' || kind == 'dictate';

  /// Options that are German words, and not English meanings.
  bool get germanOptions => const {'build', 'choose', 'picture'}.contains(kind);
}

class NewWord {
  NewWord(Json j)
    : german = j['german'],
      english = j['english'],
      plural = j['plural'] ?? '',
      picture = j['picture'] ?? '';

  final String german, english, plural, picture;
}

class Lesson {
  Lesson(Json j)
    : title = j['title'],
      unitTitle = j['unit_title'],
      newWords = [for (final x in j['intro']?['words'] ?? const []) NewWord(x)],
      note = j['intro']?['text'] ?? '',
      exercises = [for (final x in j['activities']) Exercise(x)];

  final String title, unitTitle, note;
  final List<NewWord> newWords;
  final List<Exercise> exercises;
}

class Marked {
  Marked(Json j)
    : correct = j['outcome'] == 'correct',
      message = j['message'],
      solution = j['solution'];

  final bool correct;
  final String message;

  /// Shown after a second miss.
  final String? solution;
}

/// What the server can do now. The app offers nothing that cannot work.
class Abilities {
  Abilities(Json j)
    : mara = j['mara'],
      corrections = j['corrections'],
      hears = j['hears'],
      speaks = j['speaks'],
      sees = j['sees'];

  static final none = Abilities({
    for (final key in ['mara', 'corrections', 'hears', 'speaks', 'sees']) key: false,
  });

  final bool mara, corrections, hears, speaks, sees;
}

enum Corrections { immediate, important, end }

class Preferences {
  Preferences(Json j)
    : streaks = j['streaks_on'],
      xp = j['xp_on'],
      history = j['keep_history'],
      slow = j['slow_speech'],
      immersion = j['immersion'],
      corrections = Corrections.values.byName(j['corrections']);

  final bool streaks, xp, history, slow, immersion;
  final Corrections corrections;
}

class Scene {
  Scene(Json j)
    : key = j['key'],
      group = j['group'],
      title = j['title'],
      goal = j['goal'],
      readiness = j['readiness'];

  final String key, group, title, goal, readiness;
}

/// Something Mara said, or a suggestion, with what it means.
class Line {
  Line(Json j) : german = j['german'], english = j['english'] ?? '';

  final String german, english;
}

/// One answer of the learner and Mara's reply. An unclear one was not counted.
class Turn {
  Turn(Json j)
    : unclear = j['unclear'],
      id = j['turn_id'] ?? '',
      heard = j['heard'] ?? '',
      goalReached = j['goal_reached'] ?? false,
      reply = j['unclear'] ? null : Line(j);

  final bool unclear, goalReached;
  final String id, heard;
  final Line? reply;
}

/// A better sentence in pieces. A changed piece also says what was there before.
class Correction {
  Correction(Json j)
    : said = j['said'],
      reason = j['reason'] ?? '',
      maybe = j['maybe'] ?? false,
      parts = [for (final x in j['parts']) (text: x['text'] as String, was: x['was'] as String?)];

  final String said, reason;
  final bool maybe;
  final List<({String text, String? was})> parts;

  String get better => parts.map((p) => p.text).join();
  String get wrong => parts.map((p) => p.was ?? '').where((w) => w.isNotEmpty).join(', ');
}

class Said {
  Said(Json j)
    : mara = j['speaker'] == 'mara',
      text = j['text'],
      english = j['english'] ?? '',
      corrections = [for (final x in j['corrections']) Correction(x)];

  final bool mara;
  final String text, english;
  final List<Correction> corrections;
}

class Report {
  Report(Json j)
    : id = j['id'],
      title = j['title'],
      goal = j['goal'],
      goalMet = j['goal_met'],
      wentWell = j['report']['went_well'],
      nextStep = j['report']['next_step'],
      seconds = j['report']['seconds'],
      wordsSaid = j['report']['words_said'],
      differentWords = j['report']['different_words'],
      pace = j['report']['words_a_minute'],
      helpUsed = j['report']['help_used'],
      words = [for (final x in j['report']['words']) Line(x)],
      turns = [for (final x in j['turns']) Said(x)];

  final String id, title, goal, wentWell, nextStep;
  final bool goalMet;
  final int seconds, wordsSaid, differentWords, helpUsed;
  final int? pace;
  final List<Line> words;
  final List<Said> turns;
}

class PastTalk {
  PastTalk(Json j)
    : id = j['id'],
      title = j['title'],
      goalMet = j['goal_met'],
      startedAt = DateTime.parse(j['started_at']).toLocal(),
      seconds = j['seconds'];

  final String id, title;
  final bool goalMet;
  final DateTime startedAt;
  final int seconds;
}

class Word {
  Word(Json j)
    : id = j['id'],
      german = j['german'],
      english = j['english'],
      source = j['source'],
      status = j['status'],
      plural = j['plural'],
      picture = j['picture'],
      returns = {...?(j['returns_in_minutes'] as Json?)?.cast<String, int>()};

  final String id, german, english, source, status, plural, picture;

  /// Minutes until the word comes back, for each answer.
  final Map<String, int> returns;

  static const articles = ['der', 'die', 'das'];

  /// The article of a noun, or null for any other word.
  String? get article {
    final parts = german.split(' ');
    return parts.length == 2 && articles.contains(parts.first) ? parts.first : null;
  }
}

class TextFeedback {
  TextFeedback(Json j)
    : known = j['known'],
      corrections = [for (final x in j['corrections']) Correction(x)],
      comments = (j['comments'] as Json).cast<String, String>();

  final bool known;
  final List<Correction> corrections;
  final Map<String, String> comments;
}

class PhotoWords {
  PhotoWords(Json j)
    : words = [for (final x in j['words']) Line(x)],
      sentence = Line({'german': j['sentence'], 'english': j['sentence_english']});

  final List<Line> words;
  final Line sentence;
}

class Memory {
  Memory(Json j) : id = j['id'], text = j['text'];

  final String id, text;
}

class Skill {
  Skill(Json j)
    : name = j['skill'],
      right = (j['right'] as num?)?.toDouble(),
      unsure = (j['unsure'] as num).toDouble();

  final String name;

  /// Share of recent answers that were right. Null until there are enough.
  final double? right;
  final double unsure;
}

class Challenge {
  Challenge(Json j)
    : period = j['period'] ?? '',
      title = j['title'],
      done = j['done'],
      of = j['of'];

  final String period, title;
  final int done, of;
}

class ProgressData {
  ProgressData(Json j)
    : today = Today(j),
      week = [
        for (final x in j['week']) (day: DateTime.parse(x['day']), minutes: x['minutes'] as int),
      ],
      monthDays = j['month']['days'],
      monthMinutes = j['month']['minutes'],
      monthTalks = j['month']['talks'],
      monthReviews = j['month']['reviews'],
      minutesTotal = j['minutes_total'],
      lessonsDone = j['lessons_done'],
      lessonsTotal = j['lessons_total'],
      recordings = j['recordings'],
      skills = [for (final x in j['skills']) Skill(x)],
      weak = [for (final x in j['weak']) x['name']],
      challenges = [for (final x in j['challenges']) Challenge(x)],
      achievements = [for (final x in j['achievements']) Challenge(x)],
      goal = j['path']['goal'] ?? '',
      goalDate = _day(j['path']['goal_date']),
      endAtGoal = _day(j['path']['at_goal']),
      endAtPace = _day(j['path']['at_pace']),
      minutesNeeded = j['path']['minutes_needed'];

  static DateTime? _day(dynamic text) => text == null ? null : DateTime.parse(text);

  final Today today;
  final List<({DateTime day, int minutes})> week;
  final int monthDays, monthMinutes, monthTalks, monthReviews, minutesTotal;
  final int lessonsDone, lessonsTotal, recordings;
  final List<Skill> skills;
  final List<String> weak;
  final List<Challenge> challenges, achievements;
  final String goal;
  final DateTime? goalDate, endAtGoal, endAtPace;
  final int? minutesNeeded;
}
