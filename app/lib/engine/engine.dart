import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show debugPrint;
import 'package:http/http.dart' as http;

import 'corrections.dart' show agree;
import 'coach.dart';
import 'course.dart';
import 'exams.dart';
import 'gateway.dart';
import 'learning.dart';
import 'library.dart';
import 'progress.dart';
import 'spacing.dart';
import 'store.dart';
import 'sync.dart';
import 'tutor.dart';
import 'voice.dart';

/// Keeps the learner's own keys for the AI services.
abstract interface class KeyRing {
  Future<String?> read(String service);
  Future<void> write(String service, String? key);
}

const _services = ['groq', 'google'];
const _mostBytes = 3000000;

/// Answers what the server answers, from inside the app.
///
/// It takes the place of the connection, so everything above works the same with and without a
/// server. Lessons and the record need no internet. Mara does, because she thinks with an AI
/// service that the learner's own key opens.
class Engine extends http.BaseClient {
  Engine({
    required this.store,
    required this.shelf,
    required this._read,
    required http.Client http,
    required this._keys,
    this.voice,
    this._ears,
    Spacing? spacing,
    Meeting? meeting,
  }) : _spacing = spacing ?? Spacing(),
       _gateway = Gateway(http),
       sync = Sync(
         store,
         http,
         meeting,
         () => _keys.read('sync'),
         (token) => _keys.write('sync', token),
       );

  final Store store;

  /// The courses to choose from.
  final List<CourseInfo> shelf;

  /// Reads the text of one course file.
  final Future<String> Function(String file) _read;
  final Voice? voice;
  final Ears? _ears;
  final KeyRing _keys;
  final Gateway _gateway;
  final Spacing _spacing;

  /// Tells its listeners when something from another device has arrived.
  final Sync sync;
  late final _progress = Progress(store);

  /// The open courses. All of them share one record, one voice and one gateway.
  final _desks = <String, Future<_Desk>>{};
  _Desk? _current;

  /// Reads the saved keys and the course in use. Needed once before the first request.
  Future<void> open() async {
    await _useKeys();
    final id = store.row('select course_id from profile')?['course_id'];
    if (id != null) _current = await _desk(id);
    sync.soon(changed: true);
  }

  Future<void> _useKeys() async => _gateway.use(
    usual(groq: await _keys.read(_services[0]), google: await _keys.read(_services[1])),
  );

  Future<_Desk> _desk(String id) {
    final info =
        shelf.where((c) => c.id == id).firstOrNull ??
        (throw const Refusal(404, 'course_not_found'));
    return _desks[id] ??= () async {
      try {
        return _Desk(
          await Course.open(info.file, _read),
          store,
          _spacing,
          _progress,
          _gateway,
          // The ears on this device know only German.
          info.languageCode == 'de' ? _ears : null,
        );
      } catch (_) {
        _desks.remove(id)?.ignore();
        rethrow;
      }
    }();
  }

  bool get hasLearner => store.row('select 1 from profile') != null;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    var status = 200;
    Object? reply;
    try {
      reply = await _answer(_Asked(request));
      sync.soon(changed: request.method != 'GET');
    } on Refusal catch (refusal) {
      status = refusal.status;
      reply = {'code': refusal.code};
      // The screens can explain a failed request, but not an error that is thrown at them.
      // ignore: avoid_catches_without_on_clauses
    } catch (error, trace) {
      debugPrint('$error\n$trace');
      status = 500;
      reply = {'code': 'server_error'};
    }
    final bytes = switch (reply) {
      null => Uint8List(0),
      Uint8List() => reply,
      _ => utf8.encode(jsonEncode(reply, toEncodable: _readable)),
    };
    return http.StreamedResponse(Stream.value(bytes), status, request: request);
  }

  static Object? _readable(Object? value) =>
      value is DateTime ? value.toIso8601String() : throw ArgumentError.value(value);

  Future<Object?> _answer(_Asked asked) async {
    final body = asked.body;
    switch (asked.path) {
      case ['POST', 'guest']:
        return store.change(() => _join(body));
      case ['GET', 'courses']:
        return _courses();
      case ['GET', 'keys']:
        return _whichKeys();
      case ['PUT', 'keys']:
        return _changeKeys(body);
      case ['POST', 'restore']:
        return _restore(body);
      case ['GET', 'abilities']:
        return _abilities;
      case ['GET', 'sync']:
        return {...sync.status, 'member': await sync.member};
      case ['POST', 'sync', 'join']:
        return _joinDevices(body['code']);
    }
    final learner = store.row('select id from profile')?['id'] as String?;
    if (learner == null) throw const Refusal(401, 'no_profile');
    if (asked.path case ['POST', 'enrolments']) {
      final desk = await _desk(body['course_id']);
      return store.change(() {
        final enrolment = desk.learning.enrol(learner, body);
        store.run('update profile set course_id = ?', [desk.course.id]);
        _current = desk;
        return enrolment;
      });
    }
    if (asked.path case [_, 'sync' || 'friends', ...]) return _together(asked.path, body);
    if (asked.path case [_, 'exchange', ...final rest] when rest.firstOrNull != 'help') {
      return _exchange(asked, body);
    }
    if (asked.path case ['DELETE', 'me']) await sync.leave(everything: true);
    if (asked.path case [_, 'me', ...] || ['POST', 'reports']) {
      return store.change(() => _record(asked, body, learner));
    }
    // The course can change while an answer is on its way, so each request keeps its own.
    final desk = _current ?? (throw const Refusal(409, 'not_enrolled'));
    final _Desk(:course, :tutor, :coach) = desk;
    // These wait for an AI service or a model, so each one saves its own changes.
    switch (asked.path) {
      case ['GET', 'speech']:
        return _say(asked.query['text']!, asked.query, course);
      case ['GET', 'exercises', final version, 'sound']:
        final text = course.byVersion[version]?.body['speech'];
        if (text == null) throw const Refusal(404, 'activity_not_found');
        final part = int.tryParse(asked.query['part'] ?? '');
        final said = part == null ? text : inSentences(text).elementAtOrNull(part);
        if (said == null) throw const Refusal(404, 'activity_not_found');
        return _say(said, asked.query, course);
      case ['POST', 'conversations', final talk, 'turns']:
        final sound = await asked.file();
        final spoken = asked.fields['spoken_ms'];
        return tutor.answer(
          talk,
          text: asked.fields['text'],
          sound: sound,
          spokenMs: spoken == null ? null : int.parse(spoken),
          helped: asked.fields['help_used'] == 'true',
        );
      case ['POST', 'turns', final turn, 'check']:
        return tutor.check(turn);
      case ['POST', 'turns', final turn, 'corrections', final number, 'again']:
        return tutor.again(turn, int.parse(number), (await asked.file())!);
      case ['POST', 'conversations', final talk, 'help']:
        return tutor.help(talk, body['kind']);
      case ['POST', 'conversations', final talk, 'end']:
        return tutor.end(talk);
      case ['POST', 'writings']:
        return tutor.readWriting(body['task'], body['text']);
      case ['POST', 'meaning']:
        return coach.meaning(body['text'], body['at']);
      case ['POST', 'scenes']:
        return coach.makeScene(_wish(body));
      case ['POST', 'lessons']:
        return coach.makeLesson(body['about']);
      case ['POST', 'path']:
        return coach.makePath(_wish(body));
      case ['POST', 'exam', 'task']:
        return coach.examTask();
      case ['POST', 'exam', 'scene']:
        return coach.examScene(body['about']);
      case ['POST', 'exchange', 'help', 'ideas']:
        return coach.openers((body['topics'] as List).cast());
      case ['POST', 'exchange', 'help', 'check']:
        return tutor.checkDraft(body['text']);
      case ['POST', 'photos']:
        return _look(await asked.file(), tutor);
    }
    return store.change(() => _study(asked, body, desk));
  }

  /// Brings this device to the learner's others. A new device needs no introduction: the name and
  /// everything else come from there.
  Future<Object?> _joinDevices(String code) async {
    final isNew = !hasLearner;
    await sync.join(
      code,
      ready: () {
        if (isNew) store.change(() => _join(const {'display_name': '?'}));
      },
      undo: () {
        if (isNew) store.run('delete from profile');
      },
    );
    _desks.clear();
    _current = null;
    await open();
    return sync.status;
  }

  /// Sync and friends, as a member.
  Future<Object?> _together(List<String> path, Row body) async {
    switch (path) {
      case ['POST', 'sync']:
        return {'recovery': await sync.start(_me['display_name'])};
      case ['DELETE', 'sync']:
        await sync.leave(everything: body['everything'] ?? false);
        return sync.status;
      case ['POST', 'sync', 'now']:
        await sync.now();
        return sync.status;
      case ['POST', 'sync', 'invite']:
        return sync.askAsMember('sync_invite');
      case ['POST', 'sync', 'recovery']:
        return sync.askAsMember('sync_recovery');
      case ['GET', 'friends']:
        if (!await sync.member) {
          return {'name': _me['display_name'], 'code': null, 'week': 0, 'friends': const []};
        }
        // The score should count what was done a moment ago.
        if (!sync.on) return _score();
        await sync.now();
        return sync.askAsMember('friends');
      case ['PUT', 'friends']:
        return _enter(body['name'], () async {
          final friends = await sync.askAsMember('friends_on', {'name': body['name']});
          return sync.on ? friends : _score();
        });
      case ['DELETE', 'friends']:
        final friends = await sync.askAsMember('friends_off');
        await _leaveIfAlone();
        return friends;
      case ['POST', 'friends']:
        return sync.askAsMember('friend_add', {'code': body['code']});
      case ['POST', 'friends', final id]:
        return sync.askAsMember('friend_answer', {'id': int.parse(id), 'yes': body['yes']});
    }
    throw const Refusal(404, 'not_found');
  }

  /// Does something that makes the learner a member. If it fails, they are not left as one.
  Future<Row> _enter(String name, Future<Row> Function() work) async {
    final isNew = await sync.enter(name.trim().isEmpty ? _me['display_name'] : name);
    try {
      return await work();
    } on Refusal {
      if (isNew) await sync.leave(everything: true).catchError((_) {});
      rethrow;
    }
  }

  /// Whoever uses neither friends nor the exchange nor sync needs no account.
  Future<void> _leaveIfAlone() async {
    if (sync.on) return;
    final left = await sync.askAsMember('exchange');
    if (left['me'] == null && left['friends'] != true) await sync.leave(everything: true);
  }

  /// Without sync, friends get the points of this week and nothing else of the record.
  Future<Row> _score() async {
    final (monday, points) = _week();
    final friends = await sync.askAsMember('friends_score', {'monday': monday, 'points': points});
    _told = (monday, points);
    return friends;
  }

  /// The Monday of this week, and the points since then.
  (String, int) _week() {
    final now = store.now.toLocal(), day = DateTime.utc(now.year, now.month, now.day);
    String text(DateTime day) => day.toIso8601String().substring(0, 10);
    final monday = text(day.subtract(Duration(days: day.weekday - 1)));
    final points =
        store.row(
              'select coalesce(sum(min(xp, 25)), 0) as n from practice_log '
              'where local_date >= ?',
              [monday],
            )!['n']
            as int;
    return (monday, points);
  }

  /// The score that friends saw last.
  (String, int)? _told;

  static const _alone = {'stopped': false, 'friends': false, 'me': null, 'chats': <Object>[]};

  /// The language exchange. All of it lives where the learners meet, and nothing on the device.
  Future<Object?> _exchange(_Asked asked, Row body) async {
    switch (asked.path) {
      case ['GET', _]:
        if (!await sync.member) return _alone;
        final reply = await sync.askAsMember('exchange');
        // The app looks here every minute, which also keeps the score that friends see fresh.
        if (reply['friends'] == true && !sync.on && _told != _week()) {
          await _score().then((_) {}, onError: (_) {});
        }
        return reply;
      case ['PUT', _]:
        return _enter(body['name'], () => sync.askAsMember('exchange_join', body));
      case ['DELETE', _]:
        final left = await sync.askAsMember('exchange_off');
        await _leaveIfAlone();
        return left;
      case ['GET', _, 'people']:
        return sync.askAsMember('exchange_find', {'language': asked.query['language']});
      case ['POST', _, 'invites']:
        return sync.askAsMember('exchange_invites', {
          'make': body['make'] ?? false,
          'cancel': body['cancel'],
        });
      case ['POST', _, 'enter']:
        return sync.askAsMember('exchange_enter', {'code': body['code']});
      case ['POST', _, 'people', final id]:
        return sync.askAsMember('exchange_ask', {'id': int.parse(id)});
      case ['POST', _, 'chats', final id]:
        return sync.askAsMember('exchange_answer', {'id': int.parse(id), 'yes': body['yes']});
      case ['GET', _, 'chats', final id]:
        return sync.askAsMember('exchange_read', {
          'id': int.parse(id),
          'after': int.parse(asked.query['after'] ?? '0'),
        });
      case ['POST', _, 'chats', final id, 'messages']:
        return sync.askAsMember('exchange_send', {
          'id': int.parse(id),
          'key': body['key'],
          'body': body['text'],
        });
      case ['POST', _, 'chats', final id, 'recordings']:
        return sync.askAsMember('exchange_say', {
          'id': int.parse(id),
          'key': body['key'],
          'ms': body['ms'],
          'sound': body['sound'],
        });
      case ['GET', _, 'chats', final id, 'recordings', final message]:
        return sync.askAsMember('exchange_hear', {
          'id': int.parse(id),
          'message': int.parse(message),
        });
      case ['POST', _, 'chats', final id, 'call']:
        return sync.askAsMember('exchange_call', {
          'id': int.parse(id),
          'video': body['video'],
          'answer': body['answer'],
        });
      case ['DELETE', _, 'chats', final id, 'call']:
        return sync.askAsMember('exchange_hang_up', {'id': int.parse(id)});
      case ['POST', _, 'chats', final id, 'report']:
        return sync.askAsMember('exchange_report', {
          'id': int.parse(id),
          'reason': body['reason'],
          'note': body['note'],
        });
    }
    throw const Refusal(404, 'not_found');
  }

  /// Takes a backup file in place of the record that is here. Sync ends on this device first, or
  /// what the other devices have would come back.
  Future<Object?> _restore(Row backup) async {
    try {
      store.restore(backup);
      // The file can hold anything, so whatever is wrong with it counts as not being a backup.
      // ignore: avoid_catches_without_on_clauses
    } catch (_) {
      throw const Refusal(422, 'bad_backup');
    }
    await sync.leave(everything: false);
    _desks.clear();
    _current = null;
    await open();
    return null;
  }

  static String _wish(Row body) {
    final wish = (body['wish'] as String).trim();
    if (wish.length < 3 || wish.length > 500) throw const Refusal(422, 'say_more');
    return wish;
  }

  /// The learner's settings and record as a whole, whatever course they are in.
  Object? _record(_Asked asked, Row body, String learner) {
    switch (asked.path) {
      case ['GET', 'me']:
        return _me;
      case ['PATCH', 'me']:
        for (final MapEntry(:key, :value) in body.entries) {
          final profile = const {'display_name', 'time_zone'}.contains(key);
          if (!profile && !_preferences.contains(key)) throw const Refusal(422, 'invalid_request');
          store.run('update ${profile ? 'profile' : 'preference'} set $key = ?', [value]);
        }
        return _me;
      case ['DELETE', 'me']:
        store.run('delete from profile');
        _current = null;
        return null;
      case ['GET', 'me', 'export']:
        return {for (final table in Store.tables) table: store.rows('select * from $table')};
      case ['GET', 'me', 'consents']:
        return _consents;
      case ['PUT', 'me', 'consents']:
        store.insert('consent', {
          'profile_id': learner,
          'purpose': body['purpose'],
          'granted': body['granted'],
          'notice_version': '2026-12',
          'decided_at': store.now,
        });
        return _consents;
      case ['POST', 'reports']:
        store.insert('content_report', {
          'id': Store.newId(),
          'profile_id': learner,
          'target': body['target'],
          'reason': body['reason'],
          'created_at': store.now,
        });
        return null;
    }
    throw const Refusal(404, 'not_found');
  }

  /// Everything that belongs to one course.
  Object? _study(_Asked asked, Row body, _Desk desk) {
    final _Desk(:course, :library, :learning, :tutor, :coach) = desk;
    String enrolment() => learning.enrolment['id'];
    switch (asked.path) {
      case ['GET', 'home']:
        return learning.home();
      case ['GET', 'courses', final id]:
        if (id != course.id) throw const Refusal(404, 'course_not_found');
        return learning.map();
      case ['GET', 'lessons', final id]:
        return learning.lesson(id);
      case ['POST', 'attempts']:
        final sent = (body['attempts'] as List).cast<Row>();
        final inOrder = [...sent]
          ..sort(
            (a, b) => DateTime.parse(a['device_time']).compareTo(DateTime.parse(b['device_time'])),
          );
        final results = {for (final a in inOrder) a['id']: learning.submit(a)};
        return {
          'results': [for (final a in sent) results[a['id']]],
        };
      case ['GET', 'practice']:
        return learning.practice(asked.query['skill'] ?? 'mixed');
      case ['GET', 'placement']:
        return learning.placement();
      case ['POST', 'placement']:
        return learning.place(body['answers']);
      case ['POST', 'placement', 'check']:
        return learning.allRight(body['answers']);
      case ['GET', 'progress']:
        return learning.progress();
      case ['GET', 'words']:
        return library.words(enrolment());
      case ['GET', 'words', 'due']:
        return library.due(enrolment());
      case ['POST', 'words']:
        library.save(enrolment(), body['target'], body['meaning'], body['source'] ?? 'own');
        return null;
      case ['POST', 'words', final id, 'review']:
        final (enrolment, due) = library.review(id, Answer.values.byName(body['answer']));
        _progress.log(enrolment, 'review', earned['review']!, 8);
        return {'due_at': due};
      case ['DELETE', 'words', final id]:
        library.remove(id);
        return null;
      case ['GET', 'scenes']:
        final state = _progress.readiness(enrolment());
        return [
          for (final s in [...coach.scenes, ...course.scenes])
            {
              for (final k in const ['key', 'group', 'title', 'goal']) k: s[k],
              'readiness': state[s['key']] ?? 'new',
            },
        ];
      case ['GET', 'lessons']:
        return coach.lessons;
      case ['GET', 'path']:
        return {'path': coach.path};
      case ['DELETE', 'made', final id]:
        coach.remove(id);
        return null;
      case ['GET', 'exam']:
        return coach.exam;
      case ['POST', 'exam']:
        return coach.startExam(body['mock']);
      case ['POST', 'exam', 'answers']:
        return coach.finishExam(body['attempts']);
      case ['POST', 'conversations']:
        return tutor.start(body['scene']);
      case ['GET', 'conversations']:
        return tutor.history();
      case ['GET', 'conversations', final id]:
        return tutor.finished(id);
      case ['DELETE', 'conversations', final id]:
        tutor.delete(id);
        return null;
      case ['POST', 'turns', final id, 'dispute']:
        tutor.dispute(id);
        return null;
      case ['GET', 'writings']:
        return tutor.writings();
      case ['POST', 'recordings']:
        // Only that a recording was compared. The recording itself is not kept.
        _progress.log(
          enrolment(),
          'pronunciation',
          earned['pronunciation']!,
          min(600, body['seconds']),
        );
        return null;
      case ['GET', 'memories']:
        return tutor.memories();
      case ['POST', 'memories']:
        tutor.remember(body['text']);
        return null;
      case ['DELETE', 'memories', final id]:
        tutor.forget(id);
        return null;
    }
    throw const Refusal(404, 'not_found');
  }

  static const _preferences = {
    'streaks_on',
    'xp_on',
    'reminders_on',
    'keep_history',
    'corrections',
    'slow_speech',
    'immersion',
  };

  Row get _me => store.row(
    'select p.id, display_name, interface_language, time_zone, streaks_on, xp_on, '
    'reminders_on, keep_history, corrections, slow_speech, immersion '
    'from profile p join preference on profile_id = p.id',
  )!;

  /// Every course, and for those already begun how far it is.
  Future<List<Row>> _courses() async {
    final begun = {for (final r in store.rows('select course_id from enrolment')) r['course_id']};
    return [
      for (final info in shelf)
        {
          ...info.shown,
          'current': info.id == _current?.course.id,
          'begun': begun.contains(info.id),
          if (begun.contains(info.id)) ...{
            ...(await _desk(info.id)).learning.standing,
            'varieties': varietiesOf((await _desk(info.id)).course),
          },
        },
    ];
  }

  /// One person uses this app, so joining twice continues with the record that is there.
  Row _join(Row body) {
    if (!hasLearner) {
      final id = Store.newId();
      store
        ..insert('profile', {
          'id': id,
          'display_name': body['display_name'],
          'time_zone': body['time_zone'] ?? 'UTC',
          'age_confirmed_at': store.now,
          'created_at': store.now,
        })
        ..insert('preference', {'profile_id': id});
    }
    return {'token': 'on-this-device'};
  }

  Row get _consents {
    final chosen = {
      for (final r in store.rows('select purpose, granted from consent order by id'))
        r['purpose']: r['granted'],
    };
    return {
      for (final p in const ['recordings', 'quality_review', 'research', 'training'])
        p: chosen[p] ?? false,
    };
  }

  /// What works now, so that the screens offer nothing that cannot work.
  Row get _abilities => {
    'mara': _gateway.talkers.isNotEmpty,
    'corrections': _gateway.talkers.length >= agree,
    'hears': _gateway.listeners.isNotEmpty || (_ears?.ready ?? false),
    'speaks': voice?.speaks(_current?.course.tongue.code ?? 'de') ?? false,
    'sees': _gateway.talkers.any((p) => p.sees),
  };

  Future<Row> _whichKeys() async => {
    for (final s in _services) s: (await _keys.read(s) ?? '').isNotEmpty,
  };

  /// Null leaves a key as it is and an empty text removes it.
  Future<Row> _changeKeys(Row body) async {
    for (final service in _services) {
      final key = (body[service] as String?)?.trim();
      if (key == null) continue;
      if (key.isNotEmpty && !await _gateway.accepts(service, key)) {
        throw const Refusal(422, 'key_refused');
      }
      await _keys.write(service, key.isEmpty ? null : key);
    }
    await _useKeys();
    return _whichKeys();
  }

  Future<Uint8List> _say(String text, Map<String, String> how, Course course) async {
    final voice = this.voice, language = course.tongue.code;
    if (voice == null || !voice.speaks(language)) throw const Refusal(503, 'no_voice');
    final speaker = int.tryParse(how['voice'] ?? '') ?? 1;
    return voice.say(
      text,
      language,
      slow: how['slow'] == 'true',
      speaker: speaker.clamp(0, speakers - 1),
    );
  }

  Future<Row> _look(Uint8List? picture, Tutor tutor) async {
    bool starts(List<int> bytes) =>
        picture != null &&
        picture.length > bytes.length &&
        bytes.indexed.every((b) => picture[b.$1] == b.$2);
    final kind = starts(const [0xff, 0xd8, 0xff])
        ? 'image/jpeg'
        : starts(const [0x89, 0x50, 0x4e, 0x47])
        ? 'image/png'
        : null;
    if (kind == null || picture!.length > _mostBytes) throw const Refusal(422, 'bad_picture');
    return tutor.look(picture, kind);
  }
}

/// Everything about one course while it is in use.
class _Desk {
  _Desk(this.course, Store store, Spacing spacing, Progress progress, Gateway gateway, Ears? ears)
    : library = Library(store, course, spacing) {
    learning = Learning(store, course, library, progress);
    coach = Coach(gateway, store, course, learning);
    tutor = Tutor(gateway, store, course, learning, progress, ears, coach);
  }

  final Course course;
  final Library library;
  late final Learning learning;
  late final Coach coach;
  late final Tutor tutor;
}

/// A request in the parts that matter here.
class _Asked {
  _Asked(this._request)
    : path = [_request.method, ..._request.url.pathSegments.skip(1)],
      query = _request.url.queryParameters;

  final http.BaseRequest _request;

  /// The method and the path without its version, such as `[GET, words, due]`.
  final List<String> path;
  final Map<String, String> query;

  late final Row body = switch (_request) {
    http.Request(body: final text) when text.isNotEmpty => jsonDecode(text),
    _ => const {},
  };

  Map<String, String> get fields => switch (_request) {
    http.MultipartRequest(:final fields) => fields,
    _ => const {},
  };

  Future<Uint8List?> file() async {
    final request = _request;
    if (request is! http.MultipartRequest || request.files.isEmpty) return null;
    final file = request.files.single;
    if (file.length > _mostBytes) throw const Refusal(413, 'too_long');
    return http.ByteStream(file.finalize()).toBytes();
  }
}
