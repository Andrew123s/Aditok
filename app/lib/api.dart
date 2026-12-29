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
  'word_unknown':
      'This word is not in the course list. With an AI key Aditok can look at the sentence.',
  'bad_backup': 'This file is not a backup from Aditok, or it is damaged. Nothing has changed.',
  'say_more': 'Write a little more, between 3 and 500 letters.',
  'not_good_enough':
      'The two AI models did not agree on enough exercises this time. Try once more.',
  'no_voice': "Mara's voice is not installed here.",
  'conversation_not_found': 'This conversation is over.',
  'bad_picture': 'Use a JPEG or PNG photo of at most 3 MB.',
  'too_long': 'That recording is too long. Try a shorter answer.',
  'key_refused': 'The service did not accept this key. Copy it again and check that it is whole.',
  'no_internet': 'The service did not answer. Check your internet connection.',
  'sync_not_now': 'This does not work at the moment. Everything is safe on this device.',
  'sync_unknown':
      'Aditok no longer knows this device. What you learned is still here. You can join again.',
  'sync_is_off': 'Turn on sync first.',
  'sync_full': 'There is no more room for sync at the moment. Everything is safe on this device.',
  'wrong_code': 'This code does not work. Check it, or make a new one.',
  'too_many_tries': 'That was tried too often. Wait an hour, then try again.',
  'own_code': 'This is your own code. Ask your friend for theirs.',
  'bad_name': 'Write a name with at most 40 letters.',
  'too_many_friends': 'You have reached 100 friends.',
  'adults_only': 'The exchange is only for adults of 18 or older.',
  'bad_languages':
      'Choose at least one language that you speak well, other than the ones you learn.',
  'exchange_off': 'Join the exchange first.',
  'exchange_stopped':
      'You cannot take part in the exchange at the moment, because others have reported you.',
  'too_many_invites': 'You have too many codes. Take one back, or try again in an hour.',
  'partner_gone': 'This person is not here any more.',
  'too_many_asked': 'Ten people have not answered you yet. Wait for them, or take a question back.',
  'message_too_long': 'Write between 1 and 1,000 letters.',
  'recording_too_long': 'A voice message can be up to one minute long.',
  'bad_recording': 'This recording could not be used. Please record it again.',
  'recording_gone': 'This recording is no longer there. Recordings are kept for 30 days at most.',
  'calls_off': 'Calls do not work at the moment. You can still write.',
  'call_over': 'This call is already over.',
  'voice_full': 'There is no room for voice messages at the moment. You can still write.',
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

/// A course the learner can take, and how far they are if they have begun it.
class Study {
  Study(Json j)
    : id = j['id'],
      code = j['language_code'] ?? 'de',
      name = j['name'] ?? 'German',
      ownName = j['own_name'] ?? '',
      taughtInName = j['taught_in_name'] ?? 'English',
      taughtInOwn = j['taught_in_own'] ?? 'English',
      levels = [...?(j['levels'] as List?)?.cast<String>()],
      articles = [
        ...(j['articles'] as List? ?? const ['der', 'die', 'das']).cast<String>(),
      ],
      current = j['current'] ?? true,
      begun = j['begun'] ?? true,
      level = j['level'] ?? '',
      variety = j['variety'],
      varieties = [...?(j['varieties'] as List?)?.cast<String>()],
      lessonsDone = j['lessons_done'] ?? 0,
      lessonsTotal = j['lessons_total'] ?? 0;

  /// The country whose way of speaking Mara uses, if the learner chose one.
  final String? variety;
  final List<String> varieties;
  final String id, code, name, ownName, taughtInName, taughtInOwn, level;
  final List<String> levels, articles;
  final bool current, begun;
  final int lessonsDone, lessonsTotal;

  /// Says which English course it is, because there is one for each language to learn it from.
  String get title => taughtInName == 'English' ? name : '$name from $taughtInName';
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
      lessonsTotal = j['lessons_total'],
      level = j['level'] ?? 'A1';

  final Today today;
  final String level;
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
      id = j['id'] ?? '',
      cefr = j['cefr'],
      culture = j['culture'] ?? '',
      state = j['state'],
      scene = j['scene_key'] ?? '',
      writingTask = j['writing_task'] ?? '',
      lessons = [for (final x in j['lessons']) LessonLink(x)];

  final String id, title, example, cefr, culture, state, scene, writingTask;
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
      meaning = j['body']['meaning'] ?? '',
      join = j['body']['join'] ?? ' ',
      unit = j['unit'] ?? 0,
      picture = j['body']['picture'] ?? '',
      sounds = j['body']['sounds'] ?? 0,
      task = j['body']['task'] ?? '',
      word = j['body']['word']?['text'],
      ipa = j['body']['word']?['ipa'];

  final String id, versionId, kind, prompt, before, after, title, text, meaning, join, picture;

  /// What to do with a text in an exam.
  final String task;

  /// In how many pieces the recording comes, so that a long one starts at once.
  final int sounds;

  /// Which unit a question of the placement test belongs to.
  final int unit;
  final String? word, ipa;
  final List<String> words;
  final bool done;

  bool get sound => sounds > 0;
  bool get builds => kind == 'build';
  bool get typed => kind == 'type' || kind == 'dictate';

  /// Options that are words of the language, and not their meanings.
  bool get foreignOptions => const {'build', 'choose', 'picture', 'sign'}.contains(kind);
}

class NewWord {
  NewWord(Json j)
    : target = j['target'],
      meaning = j['meaning'],
      plural = j['plural'] ?? '',
      picture = j['picture'] ?? '',
      sound = j['latin'] ?? j['ipa'] ?? '';

  final String target, meaning, plural, picture;

  /// How it is said: in Latin letters for another script, and otherwise in sound signs.
  final String sound;
}

class Lesson {
  Lesson(Json j)
    : title = j['title'],
      unitTitle = j['unit_title'],
      newWords = [for (final x in j['intro']?['words'] ?? const []) NewWord(x)],
      note = j['intro']?['text'] ?? '',
      signs = [
        for (final x in j['intro']?['signs'] ?? const [])
          (sign: x[0] as String, sound: x[1] as String),
      ],
      exercises = [for (final x in j['activities']) Exercise(x)];

  final String title, unitTitle, note;
  final List<NewWord> newWords;
  final List<({String sign, String sound})> signs;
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
  Line(Json j) : target = j['target'], meaning = j['meaning'] ?? '';

  final String target, meaning;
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
      doubt = j['doubt'] ?? false,
      parts = [for (final x in j['parts']) (text: x['text'] as String, was: x['was'] as String?)];

  final String said, reason;

  /// The recognisers differ about what was said.
  final bool maybe;

  /// Only two of three AI models would change the sentence.
  final bool doubt;
  final List<({String text, String? was})> parts;

  String get better => parts.map((p) => p.text).join();
  String get wrong => parts.map((p) => p.was ?? '').where((w) => w.isNotEmpty).join(', ');
}

class Said {
  Said(Json j)
    : mara = j['speaker'] == 'mara',
      text = j['text'],
      meaning = j['meaning'] ?? '',
      corrections = [for (final x in j['corrections']) Correction(x)];

  final bool mara;
  final String text, meaning;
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
      target = j['target'],
      meaning = j['meaning'],
      source = j['source'],
      status = j['status'],
      plural = j['plural'],
      picture = j['picture'],
      sound = j['latin'] ?? j['ipa'] ?? '',
      returns = {...?(j['returns_in_minutes'] as Json?)?.cast<String, int>()};

  final String id, target, meaning, source, status, plural, picture, sound;

  /// Minutes until the word comes back, for each answer.
  final Map<String, int> returns;

  /// The article of a noun, or null for any other word and in a language without [articles].
  String? article(List<String> articles) {
    final parts = target.split(' ');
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
      sentence = Line({'target': j['sentence'], 'meaning': j['sentence_meaning']});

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
      level = j['level'] ?? 'A1',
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
  final String level;
  final List<Skill> skills;
  final List<String> weak;
  final List<Challenge> challenges, achievements;
  final String goal;
  final DateTime? goalDate, endAtGoal, endAtPace;
  final int? minutesNeeded;
}

/// What a word in a text means there.
class Meaning {
  Meaning(Json j) : target = j['target'], meaning = j['meaning'], note = j['note'], ai = j['ai'];

  final String target, meaning, note;
  final bool ai;
}

class GoalPath {
  GoalPath(Json j)
    : wish = j['wish'],
      units = [
        for (final x in j['units'])
          (
            title: x['title'] as String,
            level: x['cefr'] as String,
            why: x['why'] as String,
            lesson: x['lesson_id'] as String,
            done: x['done'] as bool,
          ),
      ],
      situations = [
        for (final x in j['situations']) (title: x['title'] as String, wish: x['wish'] as String),
      ];

  final String wish;
  final List<({String title, String level, String why, String lesson, bool done})> units;
  final List<({String title, String wish})> situations;
}

class ExamInfo {
  ExamInfo(Json j)
    : name = j['name'],
      level = j['level'],
      note = j['note'],
      writes = j['writes'],
      speaks = j['speaks'],
      parts = [
        for (final x in j['parts'])
          (key: x['key'] as String, title: x['title'] as String, questions: x['questions'] as int),
      ],
      mocks = [for (final x in j['mocks']) MockExam(x)],
      results = [for (final x in j['results']) ExamResult(x)];

  final String name, level, note;

  /// Whether the exam has a writing and a speaking part.
  final bool writes, speaks;
  final List<({String key, String title, int questions})> parts;
  final List<MockExam> mocks;
  final List<ExamResult> results;
}

/// A whole practice exam in the shape of a real one.
class MockExam {
  MockExam(Json j)
    : id = j['id'],
      name = j['name'],
      note = j['note'],
      parts = [
        for (final x in j['parts'])
          (
            key: x['key'] as String,
            title: x['title'] as String,
            questions: x['questions'] as int,
            minutes: x['minutes'] as int,
          ),
      ],
      tasks = [
        for (final x in j['tasks'])
          (
            writes: x['kind'] == 'write',
            title: x['title'] as String,
            amount: x['amount'] as int,
            text: x['text'] as String,
          ),
      ];

  final String id, name;

  /// How it differs from the real one. Empty when it is as long and has the same parts.
  final String note;
  final List<({String key, String title, int questions, int minutes})> parts;

  /// The amount is words to write or minutes to speak.
  final List<({bool writes, String title, int amount, String text})> tasks;
}

class ExamPart {
  ExamPart(Json j)
    : key = j['key'],
      title = j['title'],
      time = Duration(minutes: j['minutes']),
      questions = [for (final x in j['activities']) Exercise(x)];

  final String key, title;
  final Duration time;
  final List<Exercise> questions;
}

class ExamAnswer {
  ExamAnswer(this.question, this.answer, this.took) : at = DateTime.now();

  final Exercise question;

  /// Empty when there was none.
  final List<String> answer;
  final Duration took;
  final DateTime at;
}

class ExamResult {
  ExamResult(Json j)
    : name = j['name'],
      takenAt = j['taken_at'] == null ? null : DateTime.parse(j['taken_at']).toLocal(),
      parts = [
        for (final x in j['parts'])
          (title: x['title'] as String, right: x['right'] as int, of: x['of'] as int),
      ],
      mistakes = [
        for (final x in j['mistakes'] ?? const [])
          (
            prompt: x['prompt'] as String,
            sentence: x['sentence'] as String,
            yours: x['yours'] as String,
            right: x['right'] as String,
            why: x['why'] as String,
          ),
      ];

  final String name;
  final DateTime? takenAt;
  final List<({String title, int right, int of})> parts;
  final List<({String prompt, String sentence, String yours, String right, String why})> mistakes;
}

/// An extra lesson that an AI made. [made] is what to remove it by.
typedef ExtraLesson = ({String id, String title, String made});

/// The learner among their friends. Without a code they have not turned friends on.
class Friends {
  Friends(Json j)
    : name = j['name'],
      code = j['code'],
      week = j['week'],
      all = [for (final x in j['friends']) Friend(x)];

  final String name;
  final String? code;
  final int week;
  final List<Friend> all;

  /// Friends who said yes and the learner, best week first.
  List<({String name, int week, Friend? friend})> get ranked => [
    (name: name, week: week, friend: null),
    for (final f in all)
      if (f.state == 'friend') (name: f.name, week: f.week!, friend: f),
  ]..sort((a, b) => b.week != a.week ? b.week - a.week : a.name.compareTo(b.name));
}

class Friend {
  Friend(Json j) : id = j['id'], name = j['name'], state = j['state'], week = j['week'];

  final int id;
  final String name;

  /// `friend`, `asked` when the learner waits for an answer, `asks` when the other one does.
  final String state;

  /// This week's points. Null until both said yes.
  final int? week;
}

/// What others see of a learner in the language exchange.
class Person {
  Person(Json j)
    : id = j['id'],
      name = j['name'],
      speaks = [...(j['speaks'] as List).cast<String>()],
      goals = (j['goals'] as Map).cast<String, String>(),
      topics = [...(j['topics'] as List).cast<String>()],
      mutual = j['mutual'] ?? false;

  final int id;
  final String name;
  final List<String> speaks, topics;

  /// The level in each language they learn.
  final Map<String, String> goals;

  /// They also learn a language that the learner speaks. Known only of people who were found.
  final bool mutual;
}

class Chat {
  Chat(Json j)
    : person = Person(j),
      state = j['state'],
      last = j['last'],
      lastMine = j['last_mine'] ?? false,
      unread = j['unread'];

  final Person person;

  /// `partner`, `asked` when the learner waits for an answer, `asks` when the other one does.
  final String state;
  final String? last;
  final bool lastMine;
  final int unread;
}

class Exchange {
  Exchange(Json j)
    : me = j['me'] == null ? null : Person(j['me']),
      stopped = j['stopped'],
      chats = [for (final x in j['chats']) Chat(x)];

  /// Null while the learner does not take part.
  final Person? me;
  final bool stopped;
  final List<Chat> chats;

  /// Messages and invitations that the learner has not seen.
  int get waiting => chats.fold(0, (n, c) => n + (c.state == 'asks' ? 1 : c.unread));
}

/// A code that brings one friend into a chat with the learner.
class Invite {
  Invite(Json j) : code = j['code'], until = DateTime.parse(j['until']).toLocal();

  final String code;
  final DateTime until;

  /// The page shows the code and opens the app. What follows the # never leaves the device.
  String get link => 'https://andrew123s.github.io/Aditok/friend/#$code';
}

/// What is new in a chat.
class News {
  News(Json j)
    : messages = [for (final x in j['messages']) Message(x)],
      calls = j['calls'] ?? false,
      call = j['call'] == null ? null : Ring(j['call']);

  final List<Message> messages;

  /// The partners can call each other.
  final bool calls;
  final Ring? call;
}

/// A call that rings or is going on.
class Ring {
  Ring(Json j) : mine = j['mine'], video = j['video'], answered = j['answered'];

  /// The learner is the one who called.
  final bool mine;
  final bool video, answered;
}

class Message {
  Message(Json j)
    : id = j['id'],
      mine = j['mine'],
      text = j['text'],
      spoken = j['ms'] == null ? null : Duration(milliseconds: j['ms']),
      at = DateTime.parse(j['at']).toLocal();

  final int id;
  final bool mine;

  /// How long the recording is, if this is a voice message.
  final Duration? spoken;
  final String text;
  final DateTime at;
}
