import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show debugPrint;
import 'package:http/http.dart' as http;

import 'corrections.dart' show agree;
import 'course.dart';
import 'gateway.dart';
import 'learning.dart';
import 'library.dart';
import 'progress.dart';
import 'spacing.dart';
import 'store.dart';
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
    required this.course,
    required http.Client http,
    required this._keys,
    this.voice,
    Ears? ears,
    Spacing? spacing,
  }) : _ears = ears,
       _gateway = Gateway(http) {
    _progress = Progress(store);
    _library = Library(store, course, spacing ?? Spacing());
    _learning = Learning(store, course, _library, _progress);
    _tutor = Tutor(_gateway, store, course, _learning, _progress, ears);
  }

  final Store store;
  final Course course;
  final Voice? voice;
  final Ears? _ears;
  final KeyRing _keys;
  final Gateway _gateway;
  late final Progress _progress;
  late final Library _library;
  late final Learning _learning;
  late final Tutor _tutor;

  /// Reads the saved keys. Needed once before the first request.
  Future<void> open() async {
    _gateway.use(
      usual(groq: await _keys.read(_services[0]), google: await _keys.read(_services[1])),
    );
  }

  bool get hasLearner => store.row('select 1 from profile') != null;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    var status = 200;
    Object? reply;
    try {
      reply = await _answer(_Asked(request));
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
        return [
          {'id': course.id, 'language_code': course.languageCode, 'name': course.name},
        ];
      case ['GET', 'keys']:
        return _whichKeys();
      case ['PUT', 'keys']:
        return _changeKeys(body);
      case ['GET', 'abilities']:
        return _abilities;
    }
    final learner = store.row('select id from profile')?['id'] as String?;
    if (learner == null) throw const Refusal(401, 'no_profile');
    // These wait for an AI service or a model, so each one saves its own changes.
    switch (asked.path) {
      case ['GET', 'speech']:
        return _say(asked.query['text']!, asked.query['slow']);
      case ['GET', 'exercises', final version, 'sound']:
        final text = course.byVersion[version]?.body['speech'];
        if (text == null) throw const Refusal(404, 'activity_not_found');
        return _say(text, asked.query['slow']);
      case ['POST', 'conversations', final talk, 'turns']:
        final sound = await asked.file();
        final spoken = asked.fields['spoken_ms'];
        return _tutor.answer(
          talk,
          text: asked.fields['text'],
          sound: sound,
          spokenMs: spoken == null ? null : int.parse(spoken),
          helped: asked.fields['help_used'] == 'true',
        );
      case ['POST', 'turns', final turn, 'check']:
        return _tutor.check(turn);
      case ['POST', 'turns', final turn, 'corrections', final number, 'again']:
        return _tutor.again(turn, int.parse(number), (await asked.file())!);
      case ['POST', 'conversations', final talk, 'help']:
        return _tutor.help(talk, body['kind']);
      case ['POST', 'conversations', final talk, 'end']:
        return _tutor.end(talk);
      case ['POST', 'writings']:
        return _tutor.readWriting(body['task'], body['text']);
      case ['POST', 'photos']:
        return _look(await asked.file());
    }
    return store.change(() => _record(asked, body, learner));
  }

  /// Everything that only reads or changes the learner's own record.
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
      case ['POST', 'enrolments']:
        return _learning.enrol(learner, body);
      case ['GET', 'home']:
        return _learning.home();
      case ['GET', 'courses', _]:
        return _learning.map();
      case ['GET', 'lessons', final id]:
        return _learning.lesson(id);
      case ['POST', 'attempts']:
        final sent = (body['attempts'] as List).cast<Row>();
        final inOrder = [...sent]
          ..sort(
            (a, b) => DateTime.parse(a['device_time']).compareTo(DateTime.parse(b['device_time'])),
          );
        final results = {for (final a in inOrder) a['id']: _learning.submit(a)};
        return {
          'results': [for (final a in sent) results[a['id']]],
        };
      case ['GET', 'practice']:
        return _learning.practice(asked.query['skill'] ?? 'mixed');
      case ['GET', 'placement']:
        return _learning.placement();
      case ['POST', 'placement']:
        return _learning.place(body['answers']);
      case ['GET', 'progress']:
        return _learning.progress();
      case ['GET', 'words']:
        return _library.words(_enrolment);
      case ['GET', 'words', 'due']:
        return _library.due(_enrolment);
      case ['POST', 'words']:
        _library.save(_enrolment, body['german'], body['english'], body['source'] ?? 'own');
        return null;
      case ['POST', 'words', final id, 'review']:
        final (enrolment, due) = _library.review(id, Answer.values.byName(body['answer']));
        _progress.log(enrolment, 'review', earned['review']!, 8);
        return {'due_at': due};
      case ['DELETE', 'words', final id]:
        _library.remove(id);
        return null;
      case ['GET', 'scenes']:
        final state = _progress.readiness(_enrolment);
        return [
          for (final s in course.scenes)
            {
              for (final k in const ['key', 'group', 'title', 'goal']) k: s[k],
              'readiness': state[s['key']] ?? 'new',
            },
        ];
      case ['POST', 'conversations']:
        return _tutor.start(body['scene']);
      case ['GET', 'conversations']:
        return _tutor.history();
      case ['GET', 'conversations', final id]:
        return _tutor.finished(id);
      case ['DELETE', 'conversations', final id]:
        _tutor.delete(id);
        return null;
      case ['POST', 'turns', final id, 'dispute']:
        _tutor.dispute(id);
        return null;
      case ['GET', 'writings']:
        return _tutor.writings();
      case ['POST', 'recordings']:
        // Only that a recording was compared. The recording itself is not kept.
        _progress.log(
          _enrolment,
          'pronunciation',
          earned['pronunciation']!,
          min(600, body['seconds']),
        );
        return null;
      case ['GET', 'memories']:
        return _tutor.memories();
      case ['POST', 'memories']:
        _tutor.remember(body['text']);
        return null;
      case ['DELETE', 'memories', final id]:
        _tutor.forget(id);
        return null;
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

  String get _enrolment => _learning.enrolment['id'];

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
    'hears': _gateway.listeners.isNotEmpty || _ears != null,
    'speaks': voice != null,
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
    await open();
    return _whichKeys();
  }

  Future<Uint8List> _say(String text, String? slow) async {
    if (voice == null) throw const Refusal(503, 'no_voice');
    return voice!.say(text, slow: slow == 'true');
  }

  Future<Row> _look(Uint8List? picture) async {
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
    return _tutor.look(picture, kind);
  }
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
