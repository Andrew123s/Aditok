import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' hide Uint8List;
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:uuid/uuid.dart';

import 'api.dart';
import 'server.dart';
import 'engine/melody.dart';
import 'engine/packs.dart';
import 'reminders.dart';
import 'engine/course.dart' show inSentences;
import 'line.dart';
import 'sound.dart';

/// Where the sign-in token is kept: Keychain, Keystore or the desktop's credential store.
abstract interface class TokenStore {
  Future<String?> saved();
  Future<void> save(String? token);
}

class SecureTokenStore implements TokenStore {
  static const _storage = FlutterSecureStorage();
  static const _key = 'aditok_token';

  @override
  Future<String?> saved() => _storage.read(key: _key);

  @override
  Future<void> save(String? token) => _storage.write(key: _key, value: token);
}

enum Stage { starting, startFailed, signedOut, ready }

/// Who is signed in, their course, and the settings kept on this device.
class Session extends ChangeNotifier {
  Session({
    required this.api,
    required this.server,
    required this.tokens,
    required this.settings,
    required this.sounds,
    this.newLine,
    this.shareText,
    this.zone,
  });

  final Api api;
  final Server server;
  final TokenStore tokens;
  final SharedPreferencesAsync settings;
  final Sounds sounds;

  /// Makes the line for one call. Null where calls are not possible.
  final CallLine Function()? newLine;

  /// Lets the learner send a text with another app. Null where the device has no such page.
  final Future<void> Function(String text)? shareText;

  /// The time zone of this device, such as Europe/Berlin, so that a day ends when it does here.
  final Future<String?> Function()? zone;

  Stage stage = Stage.starting;
  String problem = '';
  String name = '';
  Study? _study;

  /// Whether the placement test comes first now. The screens clear it once they show the test.
  bool placeFirst = false;
  bool? dark;

  /// Habits of this device, not of the learner's record.
  int voice = 1;
  bool handsFree = false, street = false;

  /// The hour of the daily reminder, or null without one.
  int? remindAt;
  late final reminders = Reminders(() async => await zone?.call());
  Abilities can = Abilities.none;
  late Preferences preferences;

  /// The course in use.
  Study get study => _study!;
  String get courseId => study.id;

  Future<void> start() async {
    stage = Stage.starting;
    notifyListeners();
    try {
      dark ??= await settings.getBool('dark');
      voice = await settings.getInt('voice') ?? voice;
      handsFree = await settings.getBool('hands_free') ?? handsFree;
      street = await settings.getBool('street') ?? street;
      remindAt = await settings.getInt('remind_at');
      api.base = await server.find();
      packs?.removeListener(_packsChanged);
      packs?.addListener(_packsChanged);
      server.news?.removeListener(_newsCame);
      server.news?.addListener(_newsCame);
      offersSync = usesOwnKeys && (await together())['offered'];
      api.token = await tokens.saved();
      if (api.token == null) {
        stage = Stage.signedOut;
      } else {
        await _load();
      }
    } on ApiException catch (error) {
      if (error.signedOut) {
        await _forget();
      } else {
        stage = Stage.startFailed;
        problem = error.message;
      }
    }
    notifyListeners();
  }

  /// Whether the learner's own keys open the AI services.
  bool get usesOwnKeys => server.isOwn;

  /// The speech models that this device downloads. Null where they came with the app.
  Packs? get packs => server.packs;

  /// Mara's own voice for this language is still to be downloaded.
  bool get voiceMissing => !(packs?.has(voicePackOf(study.code)) ?? true);

  Future<void> _packsChanged() async {
    if (packs!.busy || stage != Stage.ready) return;
    can = Abilities(await api.call('GET', '/abilities'));
    notifyListeners();
  }

  /// Whether this app knows a place where devices and friends can meet.
  bool offersSync = false;

  /// Counts what came from other devices, so that the page on the screen is read again.
  int news = 0;

  Future<void> _newsCame() async {
    if (stage != Stage.ready) return;
    _use(await api.call('GET', '/me') as Json);
    await _loadStudy();
    news++;
    notifyListeners();
  }

  // Together with other devices and other people

  Future<Json> together() async => await api.call('GET', '/sync') as Json;

  /// Returns the recovery code.
  Future<String> startSync() async => (await api.call('POST', '/sync'))['recovery'];

  Future<void> joinSync(String code) async {
    await api.call('POST', '/sync/join', {'code': code});
    await start();
  }

  Future<String> inviteDevice() async => (await api.call('POST', '/sync/invite'))['code'];
  Future<String> newRecovery() async => (await api.call('POST', '/sync/recovery'))['recovery'];
  Future<Json> syncNow() async => await api.call('POST', '/sync/now') as Json;
  Future<Json> leaveSync({bool everything = false}) async =>
      await api.call('DELETE', '/sync', {'everything': everything}) as Json;

  Future<Friends> friends() async => Friends(await api.call('GET', '/friends'));
  Future<Friends> showToFriends(String name) async =>
      Friends(await api.call('PUT', '/friends', {'name': name}));
  Future<Friends> leaveFriends() async => Friends(await api.call('DELETE', '/friends'));
  Future<Friends> addFriend(String code) async =>
      Friends(await api.call('POST', '/friends', {'code': code}));
  Future<Friends> answerFriend(int id, {required bool yes}) async =>
      Friends(await api.call('POST', '/friends/$id', {'yes': yes}));

  /// Messages and invitations that the learner has not seen, as far as the app knows.
  final waiting = ValueNotifier(0);

  Exchange _exchange(Json reply) {
    final exchange = Exchange(reply);
    waiting.value = exchange.waiting;
    return exchange;
  }

  Future<Exchange> exchange() async => _exchange(await api.call('GET', '/exchange'));
  Future<Exchange> joinExchange({
    required String name,
    required List<String> speaks,
    required Map<String, String> goals,
    required List<String> topics,
    required bool adult,
  }) async => _exchange(
    await api.call('PUT', '/exchange', {
      'name': name,
      'speaks': speaks,
      'goals': goals,
      'learns': study.code,
      'topics': topics,
      'adult': adult,
    }),
  );
  Future<Exchange> leaveExchange() async => _exchange(await api.call('DELETE', '/exchange'));

  /// People who speak a language that the learner learns: [language], or any of them.
  Future<List<Person>> findPeople([String? language]) async => [
    for (final x in (await api.call(
      'GET',
      '/exchange/people${language == null ? '' : '?language=$language'}',
    ))['people'])
      Person(x),
  ];

  /// The learner's open codes, after making one or taking one back.
  Future<List<Invite>> invites({bool make = false, String? cancel}) async => [
    for (final x in (await api.call('POST', '/exchange/invites', {
      'make': make,
      'cancel': cancel,
    }))['invites'])
      Invite(x),
  ];

  /// Uses a friend's code and returns the chat that is open now.
  Future<Chat> enterCode(String code) async {
    final Json reply = await api.call('POST', '/exchange/enter', {'code': code});
    friendCode = null;
    return _exchange(reply).chats.firstWhere((c) => c.person.id == reply['met']);
  }

  /// A friend's code from a link, until it is used.
  String? friendCode;

  /// Whether the page that uses the code comes next. The screens clear it once they show it.
  bool followLink = false;

  /// Somebody opened a friend's link: aditok://friend/CODE.
  void openLink(Uri link) {
    final code = link.host == 'friend' ? link.pathSegments.firstOrNull : null;
    if (code == null || !RegExp(r'^[A-Za-z0-9]{8}$').hasMatch(code)) return;
    friendCode = code.toUpperCase();
    followLink = true;
    notifyListeners();
  }

  Future<Exchange> askPerson(int id) async =>
      _exchange(await api.call('POST', '/exchange/people/$id'));

  /// Yes to somebody who asked, or the end of a chat for good.
  Future<Exchange> answerPerson(int id, {required bool yes}) async =>
      _exchange(await api.call('POST', '/exchange/chats/$id', {'yes': yes}));
  Future<News> chat(int id, {required int after}) async =>
      News(await api.call('GET', '/exchange/chats/$id?after=$after'));

  /// Calls a partner, or takes their call with [answer].
  Future<({String url, String ticket})> call(
    int id, {
    required bool video,
    required bool answer,
  }) async {
    final ring = await api.call('POST', '/exchange/chats/$id/call', {
      'video': video,
      'answer': answer,
    });
    return (url: ring['url'] as String, ticket: ring['ticket'] as String);
  }

  /// The call that is going on with a partner, without reading the messages.
  Future<Ring?> callWith(int id) async => (await chat(id, after: _farAway)).call;
  static const _farAway = 1 << 52;
  Future<void> hangUp(int id) => api.call('DELETE', '/exchange/chats/$id/call');

  /// The same [key] again does not write the message twice.
  Future<void> sendMessage(int id, {required String key, required String text}) =>
      api.call('POST', '/exchange/chats/$id/messages', {'key': key, 'text': text});

  /// The same with something said. [sound] is what `pack` made of the recording.
  Future<void> sendRecording(
    int id, {
    required String key,
    required Uint8List sound,
    required Duration length,
  }) => api.call('POST', '/exchange/chats/$id/recordings', {
    'key': key,
    'ms': length.inMilliseconds,
    'sound': base64Encode(sound),
  });
  Future<Uint8List> recording(int id, int message) async =>
      base64Decode((await api.call('GET', '/exchange/chats/$id/recordings/$message'))['sound']);
  Future<void> reportPerson(int id, {required String reason, required String note}) =>
      api.call('POST', '/exchange/chats/$id/report', {'reason': reason, 'note': note});
  Future<List<Line>> openers(List<String> topics) async => [
    for (final x in (await api.call('POST', '/exchange/help/ideas', {'topics': topics}))['openers'])
      Line(x),
  ];
  Future<TextFeedback> checkDraft(String text) async =>
      TextFeedback(await api.call('POST', '/exchange/help/check', {'text': text}));

  Future<void> _load() async {
    final me = await api.call('GET', '/me') as Json;
    _use(me);
    final here = await zone?.call();
    if (here != null && here != me['time_zone']) {
      try {
        await api.call('PATCH', '/me', {'time_zone': here});
      } on ApiException {
        // The server does not know this zone. The one it has stays.
      }
    }
    await _loadStudy();
  }

  Future<void> _loadStudy() async {
    final all = await studies();
    _study = all.where((s) => s.current).firstOrNull;
    can = Abilities(await api.call('GET', '/abilities'));
    // Whoever closed the app before choosing a language chooses one now.
    stage = _study == null ? Stage.signedOut : Stage.ready;
  }

  Future<List<Study>> studies() async => [
    for (final x in await api.call('GET', '/courses')) Study(x),
  ];

  /// Changes the language, the level or both. Without a level it stays where it was, unless the
  /// language is new or a [test] is wanted: then the placement test comes first.
  Future<void> choose(Study study, {String? level, String? unit, bool test = false}) async {
    await api.call('POST', '/enrolments', {'course_id': study.id, 'level': ?level, 'unit': ?unit});
    await _loadStudy();
    placeFirst = level == null && unit == null && (test || !study.begun);
    notifyListeners();
  }

  void _use(Json me) {
    name = me['display_name'];
    preferences = Preferences(me);
  }

  Future<void> change(Json changes) async {
    _use(await api.call('PATCH', '/me', changes));
    notifyListeners();
  }

  Future<void> join({
    required String name,
    required String goal,
    required int minutes,
    DateTime? by,
    Study? study,
    String? level,
  }) async {
    // A second try after a failure continues with the account the first one made.
    if (api.token == null) {
      final guest = await api.call('POST', '/guest', {'display_name': name, 'age_confirmed': true});
      api.token = guest['token'];
      await tokens.save(api.token);
    }
    final chosen = study ?? (await studies()).first;
    await api.call('POST', '/enrolments', {
      'course_id': chosen.id,
      'goal': goal,
      'daily_minutes': minutes,
      'goal_date': _date(by),
      'level': ?level,
    });
    placeFirst = level == null && chosen.levels.length > 1;
    await _load();
    notifyListeners();
  }

  Future<void> setGoal({required String goal, required int minutes, DateTime? by}) => api.call(
    'POST',
    '/enrolments',
    {'course_id': courseId, 'goal': goal, 'daily_minutes': minutes, 'goal_date': _date(by)},
  );

  static String? _date(DateTime? day) => day?.toIso8601String().substring(0, 10);

  Future<void> setDark(bool value) async {
    dark = value;
    notifyListeners();
    await settings.setBool('dark', value);
  }

  Future<void> setVoice(int value) async {
    voice = value;
    notifyListeners();
    await settings.setInt('voice', value);
  }

  Future<void> setHandsFree(bool value) async {
    handsFree = value;
    notifyListeners();
    await settings.setBool('hands_free', value);
  }

  Future<void> setStreet(bool value) async {
    street = value;
    notifyListeners();
    await settings.setBool('street', value);
  }

  /// False when this device does not let Aditok remind.
  Future<bool> setReminder(int? hour) async {
    final fine = hour == null || await reminders.daily(hour, study.name);
    if (hour == null) await reminders.off();
    if (!fine) return false;
    remindAt = hour;
    notifyListeners();
    hour == null ? await settings.remove('remind_at') : await settings.setInt('remind_at', hour);
    return true;
  }

  Future<void> setVariety(String variety) async {
    await api.call('POST', '/enrolments', {'course_id': courseId, 'variety': variety});
    await _loadStudy();
    notifyListeners();
  }

  /// Everything in one file, without the AI keys.
  Future<Uint8List> backup() async => utf8.encode(jsonEncode(await export()));

  /// Takes such a file in place of what is here now.
  Future<void> restore(Uint8List file) async {
    Object? data;
    try {
      data = jsonDecode(utf8.decode(file));
    } on FormatException {
      // Refused below like any other wrong file.
    }
    await api.call('POST', '/restore', data is Json ? data : const <String, Object>{});
    await start();
  }

  Future<dynamic> export() => api.call('GET', '/me/export');

  Future<void> deleteAccount() async {
    await api.call('DELETE', '/me');
    await _forget();
    notifyListeners();
  }

  Future<void> _forget() async {
    await tokens.save(null);
    api.token = null;
    stage = Stage.signedOut;
  }

  Future<HomeData> home() async => HomeData(await api.call('GET', '/home?course_id=$courseId'));

  Future<List<Unit>> course() async => [
    for (final unit in (await api.call('GET', '/courses/$courseId'))['units']) Unit(unit),
  ];

  Future<Lesson> lesson(String id) async => Lesson(await api.call('GET', '/lessons/$id'));

  Future<Marked> submit({
    required String attemptId,
    required Exercise exercise,
    required List<String> answer,
    required bool helped,
    required Duration took,
    required DateTime at,
  }) async {
    final reply = await api.call('POST', '/attempts', {
      'attempts': [
        {
          'id': attemptId,
          'activity_version_id': exercise.versionId,
          'answer': answer,
          'help_used': helped,
          'duration_ms': took.inMilliseconds,
          'device_time': at.toUtc().toIso8601String(),
        },
      ],
    });
    return Marked(reply['results'][0]);
  }

  // Sound

  /// Mara reads a text aloud. Finishes when she has.
  Future<void> say(String text, {bool slow = false}) async {
    if (!can.speaks || text.isEmpty) return;
    final pace = slow || preferences.slow;
    final clock = Stopwatch()..start();
    // Sentence by sentence, so that the first can be heard while the others are still being made.
    await sounds.play([
      for (final sentence in inSentences(text))
        () async {
          final wav = await api.bytes(
            '/speech?text=${Uri.encodeQueryComponent(sentence)}&slow=$pace&voice=$voice',
          );
          if (clock.isRunning) voiceTook = (clock..stop()).elapsed;
          return wav;
        },
    ]);
  }

  Future<void> sayExercise(Exercise exercise, {bool slow = false}) async {
    final pace = slow || preferences.slow;
    await sounds.play([
      for (var n = 0; n < exercise.sounds; n++)
        () async {
          final wav = await api.bytes(
            '/exercises/${exercise.versionId}/sound?part=$n&slow=$pace&voice=$voice',
          );
          return street ? inTheStreet(wav) : wav;
        },
    ]);
  }

  // Mara

  /// How long the last answer and the last first sentence of speech took to make.
  Duration? answerTook, voiceTook;

  Future<List<Scene>> scenes() async => [
    for (final x in await api.call('GET', '/scenes?course_id=$courseId')) Scene(x),
  ];

  Future<({String id, String goal, Line opening})> startTalk(String scene) async {
    final j = await api.call('POST', '/conversations', {'course_id': courseId, 'scene': scene});
    return (id: j['id'] as String, goal: j['scene']['goal'] as String, opening: Line(j));
  }

  Future<Turn> answer(String talk, {String? text, Recording? spoken, bool helped = false}) async {
    final clock = Stopwatch()..start();
    final reply = await api.upload(
      '/conversations/$talk/turns',
      fields: {
        'text': ?text,
        if (spoken != null) 'spoken_ms': '${spoken.length.inMilliseconds}',
        'help_used': '$helped',
      },
      name: 'sound',
      file: spoken?.wav,
    );
    answerTook = clock.elapsed;
    return Turn(reply);
  }

  /// Null when too few AI models could answer, so nothing is known about the sentence.
  Future<List<Correction>?> check(String turn) async {
    final j = await api.call('POST', '/turns/$turn/check');
    return j['known'] ? [for (final x in j['corrections']) Correction(x)] : null;
  }

  Future<({String heard, bool right})> sayAgain(String turn, int number, Recording spoken) async {
    final j = await api.upload(
      '/turns/$turn/corrections/$number/again',
      name: 'sound',
      file: spoken.wav,
    );
    return (heard: j['heard'] as String, right: j['right'] as bool);
  }

  Future<void> dispute(String turn) => api.call('POST', '/turns/$turn/dispute');

  Future<Line> help(String talk, {required bool whole}) async => Line(
    await api.call('POST', '/conversations/$talk/help', {'kind': whole ? 'answer' : 'starter'}),
  );

  /// Null when the learner said nothing, so there is nothing to report or keep.
  Future<Report?> endTalk(String talk) async {
    final j = await api.call('POST', '/conversations/$talk/end');
    return j['empty'] == true ? null : Report(j);
  }

  Future<List<PastTalk>> talks() async => [
    for (final x in await api.call('GET', '/conversations?course_id=$courseId')) PastTalk(x),
  ];

  Future<Report> report(String talk) async => Report(await api.call('GET', '/conversations/$talk'));

  Future<void> deleteTalk(String talk) => api.call('DELETE', '/conversations/$talk');

  Future<List<Memory>> memories() async => [
    for (final x in await api.call('GET', '/memories?course_id=$courseId')) Memory(x),
  ];

  Future<void> remember(String text) =>
      api.call('POST', '/memories', {'course_id': courseId, 'text': text});

  Future<void> forget(String memory) => api.call('DELETE', '/memories/$memory');

  Future<Scene> makeScene(String wish) async =>
      Scene(await api.call('POST', '/scenes', {'wish': wish}));

  Future<void> removeMade(String id) => api.call('DELETE', '/made/$id');

  // Made for the learner

  Future<Meaning> meaning(String text, int at) async =>
      Meaning(await api.call('POST', '/meaning', {'text': text, 'at': at}));

  Future<List<ExtraLesson>> extraLessons() async => [
    for (final x in await api.call('GET', '/lessons'))
      (id: x['id'], title: x['title'], made: x['made']),
  ];

  /// New exercises, about a grammar point or about what is weak. Returns the lesson's id.
  Future<String> makeLesson({String? about}) async =>
      (await api.call('POST', '/lessons', {'about': about}))['id'];

  Future<GoalPath?> path() async {
    final j = (await api.call('GET', '/path'))['path'];
    return j == null ? null : GoalPath(j);
  }

  Future<void> makePath(String wish) => api.call('POST', '/path', {'wish': wish});

  // Exam practice

  Future<ExamInfo> exam() async => ExamInfo(await api.call('GET', '/exam'));

  Future<List<ExamPart>> startExam([MockExam? mock]) async => [
    for (final x in (await api.call('POST', '/exam', {'mock': ?mock?.id}))['parts']) ExamPart(x),
  ];

  Future<ExamResult> finishExam(List<ExamAnswer> answers) async => ExamResult(
    await api.call('POST', '/exam/answers', {
      'attempts': [
        for (final x in answers)
          {
            'id': const Uuid().v7(),
            'activity_version_id': x.question.versionId,
            'answer': x.answer,
            'duration_ms': x.took.inMilliseconds,
            'device_time': x.at.toUtc().toIso8601String(),
          },
      ],
    }),
  );

  Future<String> examTask() async => (await api.call('POST', '/exam/task'))['task'];

  /// With [about] Mara takes this task, and otherwise one that she thinks of.
  Future<Scene> examScene([String? about]) async =>
      Scene(await api.call('POST', '/exam/scene', {'about': ?about}));

  // Practice

  Future<Lesson> practice(String skill) async =>
      Lesson(await api.call('GET', '/practice?course_id=$courseId&skill=$skill'));

  /// Questions for every unit, and the unit to begin asking at.
  Future<({List<Exercise> questions, int from})> placement() async {
    final j = await api.call('GET', '/placement?course_id=$courseId');
    return (
      questions: [for (final x in j['questions']) Exercise(x)],
      from: (j['first_unit'] ?? 0) as int,
    );
  }

  /// Whether these answers of the placement test are right.
  Future<bool> allRight(Map<String, String> answers) async => (await api.call(
    'POST',
    '/placement/check',
    {'course_id': courseId, 'answers': answers},
  ))['right'];

  /// The unit to start with and its level.
  Future<({String title, String level})> place(Map<String, String> answers) async {
    final j = await api.call('POST', '/placement', {'course_id': courseId, 'answers': answers});
    await _loadStudy();
    return (title: j['title'] as String, level: (j['cefr'] ?? '') as String);
  }

  Future<TextFeedback> write(String task, String text) async => TextFeedback(
    await api.call('POST', '/writings', {'course_id': courseId, 'task': task, 'text': text}),
  );

  Future<PhotoWords> look(Uint8List picture) async => PhotoWords(
    await api.upload('/photos', fields: {'course_id': courseId}, name: 'picture', file: picture),
  );

  /// How Mara and the learner say a sentence. Null when there is too little voice in one of them.
  Future<(Melody, Melody)?> melodies(String sentence, Recording mine) async {
    final hers = await api.bytes('/speech?text=${Uri.encodeQueryComponent(sentence)}&voice=$voice');
    return compute(_melodies, (hers, mine.wav));
  }

  static (Melody, Melody)? _melodies((Uint8List, Uint8List) sounds) {
    final hers = Melody.of(sounds.$1), mine = Melody.of(sounds.$2);
    return hers == null || mine == null ? null : (hers, mine);
  }

  Future<void> compared(Duration length) => api.call('POST', '/recordings', {
    'course_id': courseId,
    'seconds': length.inSeconds.clamp(1, 600),
  });

  Future<void> reportProblem(String target, String reason) =>
      api.call('POST', '/reports', {'target': target, 'reason': reason});

  // Words and progress

  Future<List<Word>> words() async => [
    for (final x in await api.call('GET', '/words?course_id=$courseId')) Word(x),
  ];

  Future<List<Word>> wordsDue() async => [
    for (final x in await api.call('GET', '/words/due?course_id=$courseId')) Word(x),
  ];

  Future<void> saveWord(String target, String meaning, String source) => api.call(
    'POST',
    '/words',
    {'course_id': courseId, 'target': target, 'meaning': meaning, 'source': source},
  );

  Future<void> review(String word, String answer) =>
      api.call('POST', '/words/$word/review', {'answer': answer});

  Future<void> removeWord(String word) => api.call('DELETE', '/words/$word');

  Future<ProgressData> progress() async =>
      ProgressData(await api.call('GET', '/progress?course_id=$courseId'));

  // The learner's own keys for the AI services

  Future<Map<String, bool>> keys() async => (await api.call('GET', '/keys') as Json).cast();

  Future<void> setKey(String service, String key) async {
    await api.call('PUT', '/keys', {service: key});
    can = Abilities(await api.call('GET', '/abilities'));
    notifyListeners();
  }
}
