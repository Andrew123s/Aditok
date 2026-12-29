import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'package:material_ui/material_ui.dart';

import '../api.dart';
import '../engine/adpcm.dart';
import '../engine/store.dart' show Store;
import '../language.dart';
import '../parts.dart';
import '../session.dart';
import '../theme.dart';
import 'call.dart';
import 'corrections.dart';
import 'nav.dart';
import 'together.dart' show CodeText, EnterCode, SyncScreen, Working, inGroups;

/// The database keeps the same list, so that nobody can write to strangers through it.
const _topics = [
  'food', 'travel', 'music', 'films', 'books', 'sport', 'work', 'study', 'family', 'nature', //
  'games', 'news',
];

const _reasons = {
  'sexual': 'Sexual messages',
  'insults': 'Insults or hate',
  'money': 'Asks for money or data',
  'minor': 'Is under 18',
  'other': 'Something else',
};

String _capital(String word) => word[0].toUpperCase() + word.substring(1);

String _languages(Iterable<String> codes, Map<String, String> names) =>
    codes.map((c) => names[c] ?? c).join(', ');

String _goals(Map<String, String> goals, Map<String, String> names) => [
  for (final MapEntry(key: code, value: level) in goals.entries) '${names[code] ?? code} ($level)',
].join(', ');

/// `Speaks German. Learns English (A2).`
String _about(Person person, Map<String, String> names) =>
    'Speaks ${_languages(person.speaks, names)}. Learns ${_goals(person.goals, names)}.'
    '${person.topics.isEmpty ? '' : ' Likes ${person.topics.join(', ')}.'}';

String _clock(Duration time) => '${time.inMinutes}:${'${time.inSeconds % 60}'.padLeft(2, '0')}';

/// A voice message before it is sent. The key stays, so that trying again does not send it twice.
typedef _Draft = ({Uint8List sound, Duration length, String key});

/// What the page shows: the exchange, the people found, the names of the languages, the levels in
/// the languages that the learner has begun, and whether the record is also on other devices.
typedef _Page = ({
  Exchange exchange,
  List<Person> people,
  Map<String, String> names,
  Map<String, String> goals,
  bool synced,
});

/// Where learners find each other for a language exchange.
class FindScreen extends StatefulWidget {
  const FindScreen({super.key, required this.session});

  final Session session;

  @override
  State<FindScreen> createState() => _FindScreenState();
}

class _FindScreenState extends State<FindScreen> with Working {
  late Future<_Page> _page = _load();
  bool _changing = false, _leaving = false;

  /// The language to find people for. Null means every language that the learner learns.
  String? _language;
  late final Timer _timer;

  @override
  void initState() {
    super.initState();
    // Somebody may write or call while the page is open.
    _timer = Timer.periodic(const Duration(seconds: 10), (_) => _look());
  }

  @override
  void dispose() {
    _timer.cancel();
    super.dispose();
  }

  Future<void> _look() async {
    final state = WidgetsBinding.instance.lifecycleState;
    bool here() => mounted && !busy && !_changing && ModalRoute.of(context)!.isCurrent;
    if (!here() || (state != null && state != AppLifecycleState.resumed)) return;
    try {
      final before = await _page;
      if (before.exchange.me == null) return;
      final exchange = await widget.session.exchange();
      if (!here()) return;
      setState(() {
        _page = Future.value((
          exchange: exchange,
          people: before.people,
          names: before.names,
          goals: before.goals,
          synced: before.synced,
        ));
      });
    } on ApiException {
      // The next look may work.
    }
  }

  Future<_Page> _load() async {
    final session = widget.session, studies = await session.studies();
    final goals = <String, String>{};
    for (final s in studies) {
      if (s.current || s.begun && !goals.containsKey(s.code)) goals[s.code] = s.level;
    }
    var exchange = await session.exchange();
    if (exchange.me case final me? when !exchange.stopped) {
      // Whoever reached a new level since then is shown with it.
      final now = {for (final code in me.goals.keys) code: goals[code] ?? me.goals[code]!};
      if (now.entries.any((e) => me.goals[e.key] != e.value)) {
        exchange = await session.joinExchange(
          name: me.name,
          speaks: me.speaks,
          goals: now,
          topics: me.topics,
          adult: true,
        );
      }
    }
    final me = exchange.me;
    if (!(me?.goals.containsKey(_language) ?? false)) _language = null;
    return (
      exchange: exchange,
      people: me == null || exchange.stopped ? <Person>[] : await session.findPeople(_language),
      names: {for (final s in studies) s.code: s.name},
      goals: goals,
      synced: (await session.together())['on'] as bool,
    );
  }

  void _again() => setState(() {
    _page = _load();
  });

  void _do(Future<Object?> Function() work, [String? done]) => run(() async {
    await work();
    final page = await _load();
    _changing = _leaving = false;
    _page = Future.value(page);
    return done;
  });

  Future<void> _open(Chat chat, Map<String, String> names) async {
    await Nav.of(context).show(ChatScreen(session: widget.session, chat: chat, names: names));
    if (mounted) _again();
  }

  /// Joins, and uses a friend's code if there is one.
  void _join(_Shown shown, String code, Map<String, String> names) => run(() async {
    final session = widget.session;
    await session.joinExchange(
      name: shown.name,
      speaks: shown.speaks,
      goals: shown.goals,
      topics: shown.topics,
      adult: shown.adult,
    );
    try {
      if (code.isNotEmpty) await _meet(code, names);
    } finally {
      final page = await _load();
      _changing = false;
      _page = Future.value(page);
    }
    return null;
  });

  Future<void> _meet(String code, Map<String, String> names) async {
    final chat = await widget.session.enterCode(code);
    if (mounted) unawaited(_open(chat, names));
  }

  @override
  Widget build(BuildContext context) => AreaPage(
    headline: (size) =>
        Headline('Find a ', 'partner', '.', size: size, color: Palette.of(context).tealText),
    children: [
      Loaded(
        future: _page,
        retry: _again,
        builder: (context, page) => Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: page.exchange.me == null || _changing
              ? [
                  _Introduction(
                    me: page.exchange.me,
                    name: widget.session.name,
                    code: widget.session.friendCode ?? '',
                    names: page.names,
                    learning: page.goals,
                    busy: busy,
                    done: (shown, code) => _join(shown, code, page.names),
                  ),
                  if (note != null) Note(key: noted, note!),
                ]
              : _on(context, page),
        ),
      ),
    ],
  );

  List<Widget> _on(BuildContext context, _Page page) {
    final p = Palette.of(context), session = widget.session, names = page.names;
    final exchange = page.exchange, me = exchange.me!;
    List<Chat> of(String state) => [
      for (final c in exchange.chats)
        if (c.state == state) c,
    ];
    return [
      if (exchange.stopped)
        Panel(
          color: p.rose,
          child: const Text(
            'You cannot write or meet new people at the moment, because others have reported you. '
            'Somebody will read the reports.',
          ),
        ),
      if (session.friendCode case final code?) ...[
        Panel(
          color: p.sky,
          raised: true,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('A friend has sent you the code ${inGroups(code, 4)}.'),
              const SizedBox(height: 12),
              AditokButton(
                'Open the chat',
                look: ButtonLook.learn,
                busy: busy,
                onPressed: () => run(() async {
                  await _meet(code, names);
                  return null;
                }),
              ),
              const SizedBox(height: 10),
              AditokButton(
                'Not now',
                onPressed: busy ? null : () => setState(() => session.friendCode = null),
              ),
            ],
          ),
        ),
        const SizedBox(height: 14),
      ],
      for (final Chat(:person) in of('asks')) ...[
        Panel(
          color: p.sky,
          raised: true,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('${person.name} invites you to a language exchange.'),
              Text(_about(person, names), style: Theme.of(context).textTheme.bodySmall),
              const SizedBox(height: 12),
              AditokButton(
                'Yes',
                look: ButtonLook.learn,
                onPressed: busy
                    ? null
                    : () => _do(() => session.answerPerson(person.id, yes: true)),
              ),
              const SizedBox(height: 10),
              AditokButton(
                'No, thank you',
                onPressed: busy
                    ? null
                    : () => _do(() => session.answerPerson(person.id, yes: false)),
              ),
              const SizedBox(height: 10),
              Text(
                'They are not told. You will not see each other here again.',
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ],
          ),
        ),
        const SizedBox(height: 14),
      ],
      if (exchange.chats.any((c) => c.state != 'asks')) ...[
        Text('Your partners', style: display(24, color: p.ink)),
        const SizedBox(height: 6),
        Rows([
          for (final chat in of('partner'))
            IconRow(
              tile: IconTile(Icons.chat_bubble_outline_rounded, color: p.mint),
              title: chat.person.name,
              detail: switch (chat.last) {
                null => 'Say hello',
                final last => '${chat.lastMine ? 'You: ' : ''}${_short(last)}',
              },
              trailing: chat.unread == 0 ? null : Pill('${chat.unread} new', color: Palette.ochre),
              onTap: () => _open(chat, names),
            ),
          for (final Chat(:person) in of('asked'))
            IconRow(
              tile: IconTile(Icons.hourglass_empty_rounded, color: p.paper),
              title: person.name,
              detail: 'Has not answered yet. Tap to take the invitation back.',
              onTap: busy
                  ? null
                  : () => _do(() => session.answerPerson(person.id, yes: false), 'Taken back.'),
            ),
        ]),
        const DashedLine(),
      ],
      if (note != null) ...[Note(key: noted, note!), const SizedBox(height: 14)],
      if (!exchange.stopped) ...[
        IconRow(
          tile: IconTile(Icons.qr_code_2_rounded, color: Palette.ochre),
          title: 'Invite a friend',
          detail: 'With a code or a link, or use the one you got',
          onTap: () async {
            await Nav.of(context).show(InviteScreen(session: session, names: names));
            if (mounted) _again();
          },
        ),
        ..._people(context, page, me),
      ],
      const SubHeading('More'),
      Rows([
        IconRow(
          tile: IconTile(Icons.badge_outlined, color: p.sky),
          title: 'What others see of you',
          detail: '${me.name}. ${_about(me, names)}',
          onTap: busy || exchange.stopped ? null : () => setState(() => _changing = true),
        ),
        if (!page.synced)
          IconRow(
            tile: IconTile(Icons.phonelink_lock_rounded, color: p.lilac),
            title: 'Only on this device',
            detail:
                'If you lose it or remove Aditok, your partners and chats are gone. Sync keeps '
                'them. It is free and up to you.',
            onTap: () async {
              await Nav.of(context).show(SyncScreen(session: session));
              if (mounted) _again();
            },
          ),
        IconRow(
          tile: IconTile(Icons.logout_rounded, color: p.rose),
          title: 'Leave the exchange',
          detail: 'Deletes your chats, also for your partners',
          onTap: busy ? null : () => setState(() => _leaving = true),
        ),
      ]),
      if (_leaving)
        _Sure(
          'Leave and delete all your chats?',
          stay: 'Stay',
          go: 'Leave the exchange',
          busy: busy,
          onStay: () => setState(() => _leaving = false),
          onGo: () => _do(session.leaveExchange),
        ),
    ];
  }

  /// First those with whom both can help, then the others who speak what the learner learns.
  List<Widget> _people(BuildContext context, _Page page, Person me) {
    final names = page.names;
    final wanted = _language ?? (me.goals.length == 1 ? me.goals.keys.single : null);
    final language = names[wanted] ?? 'a language you learn';
    void look(String? language) {
      _language = language;
      _again();
    }

    return [
      if (me.goals.length > 1) ...[
        const SubHeading('Find people who speak'),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            Choice('Any of these', chosen: _language == null, onTap: () => look(null)),
            for (final code in me.goals.keys)
              Choice(names[code] ?? code, chosen: _language == code, onTap: () => look(code)),
          ],
        ),
      ],
      if (page.people.isEmpty) ...[
        const SubHeading('Nobody new yet'),
        Text(
          'At the moment nobody else in the exchange speaks $language. Look again later, or invite '
          'a friend.',
        ),
      ],
      for (final (title, detail, mutual) in [
        (
          'You can help each other',
          'They speak $language and learn a language that you speak.',
          true,
        ),
        ('They also speak $language', 'They learn other languages, but they may say yes.', false),
      ])
        if (page.people.where((x) => x.mutual == mutual).toList() case final people
            when people.isNotEmpty) ...[
          SubHeading(title),
          Text(detail, style: Theme.of(context).textTheme.bodySmall),
          const SizedBox(height: 10),
          for (final person in people)
            Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: _Card(
                person,
                names: names,
                invite: busy
                    ? null
                    : () => _do(
                        () => widget.session.askPerson(person.id),
                        'Invited. The chat opens as soon as ${person.name} says yes.',
                      ),
              ),
            ),
        ],
    ];
  }

  static String _short(String text) {
    final line = text.replaceAll('\n', ' ');
    return line.characters.length > 60 ? '${line.characters.take(60)}…' : line;
  }
}

/// Somebody to invite.
class _Card extends StatelessWidget {
  const _Card(this.person, {required this.names, required this.invite});

  final Person person;
  final Map<String, String> names;
  final VoidCallback? invite;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    Widget line(String what, String detail) => Padding(
      padding: const EdgeInsets.only(top: 4),
      child: Text.rich(
        TextSpan(
          children: [
            TextSpan(
              text: '$what  ',
              style: const TextStyle(fontWeight: FontWeight.w800),
            ),
            TextSpan(text: detail),
          ],
        ),
      ),
    );
    return Panel(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              IconTile(Icons.person_outline_rounded, color: p.lilac),
              const SizedBox(width: 12),
              Expanded(
                child: Text(person.name, style: display(20, color: p.ink)),
              ),
            ],
          ),
          const SizedBox(height: 6),
          line('Speaks', _languages(person.speaks, names)),
          line('Learns', _goals(person.goals, names)),
          if (person.topics.isNotEmpty) line('Likes', person.topics.join(', ')),
          const SizedBox(height: 12),
          AditokButton('Invite ${person.name}', look: ButtonLook.learn, onPressed: invite),
        ],
      ),
    );
  }
}

/// Codes for friends, and the place to type in one.
class InviteScreen extends StatefulWidget {
  const InviteScreen({super.key, required this.session, required this.names});

  final Session session;
  final Map<String, String> names;

  @override
  State<InviteScreen> createState() => _InviteScreenState();
}

class _InviteScreenState extends State<InviteScreen> with Working {
  late Future<List<Invite>> _invites = widget.session.invites();

  void _do({bool make = false, String? cancel}) => run(() async {
    final invites = await widget.session.invites(make: make, cancel: cancel);
    _invites = Future.value(invites);
    return cancel == null ? null : 'This code no longer works.';
  });

  void _enter(String code) => run(() async {
    final nav = Nav.of(context);
    final chat = await widget.session.enterCode(code);
    unawaited(nav.show(ChatScreen(session: widget.session, chat: chat, names: widget.names)));
    return 'You and ${chat.person.name} are partners now.';
  });

  static String _message(Invite invite) =>
      'Learn languages with me in Aditok: ${invite.link}\n'
      'The code is ${inGroups(invite.code, 4)}. You can also type it in Aditok, under Find.';

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context), share = widget.session.shareText;
    return TaskPage(
      children: [
        const Headline('Learn with a ', 'friend', '.'),
        const SizedBox(height: 12),
        const Text(
          'Give a code or its link to one friend who uses Aditok. When they use it, a chat opens '
          'for both of you. Your languages do not have to fit. Whoever has the code can use it, so '
          'send it only to your friend.',
        ),
        const SizedBox(height: 16),
        AditokButton(
          'Make a code',
          look: ButtonLook.learn,
          busy: busy,
          onPressed: () => _do(make: true),
        ),
        const SizedBox(height: 14),
        Loaded(
          future: _invites,
          retry: () => setState(() {
            _invites = widget.session.invites();
          }),
          builder: (context, invites) => Column(
            children: [
              for (final invite in invites)
                Padding(
                  padding: const EdgeInsets.only(bottom: 14),
                  child: Panel(
                    color: p.sky,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        CodeText(invite.code, size: 4),
                        const SizedBox(height: 4),
                        Text(
                          'For one friend, until ${longDate(invite.until)}',
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                        const SizedBox(height: 12),
                        if (share != null) ...[
                          AditokButton(
                            'Send the link',
                            look: ButtonLook.learn,
                            onPressed: () => share(_message(invite)),
                          ),
                          const SizedBox(height: 10),
                        ],
                        AditokButton(
                          'Copy the link',
                          onPressed: () async {
                            await Clipboard.setData(ClipboardData(text: _message(invite)));
                            if (mounted) say('Copied. Paste it in a message to your friend.');
                          },
                        ),
                        const SizedBox(height: 10),
                        AditokButton(
                          'Take the code back',
                          onPressed: busy ? null : () => _do(cancel: invite.code),
                        ),
                      ],
                    ),
                  ),
                ),
            ],
          ),
        ),
        const SubHeading('Did a friend give you a code?'),
        EnterCode(hint: "Your friend's code", label: 'Open the chat', busy: busy, done: _enter),
        if (note != null) Note(key: noted, note!),
      ],
    );
  }
}

/// What a learner lets others see.
typedef _Shown = ({
  String name,
  List<String> speaks,
  Map<String, String> goals,
  List<String> topics,
  bool adult,
});

/// Asks once more before something that cannot be undone.
class _Sure extends StatelessWidget {
  const _Sure(
    this.question, {
    required this.stay,
    required this.go,
    required this.busy,
    required this.onStay,
    required this.onGo,
  });

  final String question, stay, go;
  final bool busy;
  final VoidCallback onStay, onGo;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: 12),
    child: Panel(
      color: Palette.of(context).rose,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(question, style: const TextStyle(fontWeight: FontWeight.w700)),
          const SizedBox(height: 14),
          AditokButton(stay, onPressed: onStay),
          const SizedBox(height: 10),
          AditokButton(go, look: ButtonLook.speak, busy: busy, onPressed: onGo),
        ],
      ),
    ),
  );
}

/// What others see, and that the learner is an adult.
class _Introduction extends StatefulWidget {
  const _Introduction({
    required this.me,
    required this.name,
    required this.code,
    required this.names,
    required this.learning,
    required this.busy,
    required this.done,
  });

  final Person? me;
  final String name;

  /// A friend's code from a link, or nothing.
  final String code;

  /// The names of all languages, and the levels in those that the learner has begun.
  final Map<String, String> names, learning;
  final bool busy;
  final void Function(_Shown shown, String code) done;

  @override
  State<_Introduction> createState() => _IntroductionState();
}

class _IntroductionState extends State<_Introduction> {
  late final _name = TextEditingController(text: widget.me?.name ?? widget.name);
  late final _code = TextEditingController(text: widget.code);
  late final _learns = {...(widget.me?.goals ?? widget.learning).keys};
  late final _speaks = {
    ...?widget.me?.speaks,
    if (widget.me == null && !_learns.contains('en')) 'en', // Aditok itself is in English.
  };
  late final _likes = {...?widget.me?.topics};
  late bool _adult = widget.me != null;

  /// What can be shown: the courses, and what the learner has shown so far.
  late final _levels = {...?widget.me?.goals, ...widget.learning};

  @override
  void dispose() {
    _name.dispose();
    _code.dispose();
    super.dispose();
  }

  Widget _choices(Iterable<(String, String)> all, Set<String> chosen) => Wrap(
    spacing: 8,
    runSpacing: 8,
    children: [
      for (final (key, label) in all)
        Choice(
          label,
          chosen: chosen.contains(key),
          onTap: () => setState(() => chosen.contains(key) ? chosen.remove(key) : chosen.add(key)),
        ),
    ],
  );

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    // Whoever comes from a friend's link sees the code first.
    final code = [
      SubHeading(widget.code.isEmpty ? 'Did a friend give you a code?' : "Your friend's code"),
      TextField(
        controller: _code,
        autocorrect: false,
        textCapitalization: TextCapitalization.characters,
        decoration: field(p, 'The code, if you have one'),
      ),
      if (widget.code.isNotEmpty) ...[
        const SizedBox(height: 8),
        const Text('Your chat opens as soon as you have joined.'),
      ],
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (widget.me == null) ...[
          const Text(
            'Write and talk with people who speak the language you learn, and help them with one '
            'that you speak. Nobody can write to you before you say yes.',
          ),
          if (widget.code.isNotEmpty) ...code,
        ],
        const SubHeading('Your name here'),
        TextField(
          controller: _name,
          maxLength: 40,
          decoration: field(p, 'A first name or a nickname'),
        ),
        const SubHeading('You learn'),
        _choices([
          for (final MapEntry(key: code, value: level) in _levels.entries)
            (code, '${widget.names[code] ?? code} ($level)'),
        ], _learns),
        const SizedBox(height: 8),
        Text(
          'From your courses. Choose those that others may see.',
          style: Theme.of(context).textTheme.bodySmall,
        ),
        const SubHeading('You speak well'),
        _choices([
          for (final MapEntry(key: code, value: name) in widget.names.entries)
            if (!_learns.contains(code)) (code, name),
        ], _speaks),
        const SubHeading('You like to write about'),
        _choices([for (final t in _topics) (t, _capital(t))], _likes),
        const SizedBox(height: 16),
        if (widget.me == null) ...[
          if (widget.code.isEmpty) ...code,
          const SubHeading('Before you join'),
          Panel(
            child: Column(
              children: [
                IconRow(
                  tile: IconTile(Icons.visibility_outlined, color: p.sky),
                  title: 'Others see',
                  detail:
                      'The name, languages and topics that you choose here, and your level. '
                      'Not your points, answers or conversations with Mara.',
                ),
                const DashedLine(),
                IconRow(
                  tile: IconTile(Icons.cloud_outlined, color: p.mint),
                  title: 'Messages are kept for 90 days',
                  detail:
                      'In a database in Frankfurt, and up to 14 days longer in its backups. '
                      'Recordings are kept for 30 days at most and are not in the backups. Nothing '
                      'is end-to-end encrypted. If one of you reports the other, the people who '
                      'run Aditok get the last 50 messages of that chat, with the recordings of '
                      'the person reported.',
                ),
                const DashedLine(),
                IconRow(
                  tile: IconTile(Icons.call_outlined, color: p.lilac),
                  title: 'Calls are not recorded',
                  detail:
                      'Partners can call each other, with video if they want. Sound and picture go '
                      'through the company LiveKit in the USA. Aditok only keeps the message that '
                      'there was a call.',
                ),
                const DashedLine(),
                IconRow(
                  tile: IconTile(Icons.shield_outlined, color: p.rose),
                  title: 'Stay safe',
                  detail:
                      'Aditok does not check who somebody is. Never send money, your address, '
                      'passwords or private photos. You can block and report in every chat.',
                ),
              ],
            ),
          ),
          const SizedBox(height: 14),
          Toggle(
            label: 'I am 18 or older',
            on: _adult,
            onChanged: (value) => setState(() => _adult = value),
          ),
          const SizedBox(height: 14),
        ],
        AditokButton(
          widget.me == null ? 'Join the exchange' : 'Save',
          look: ButtonLook.learn,
          busy: widget.busy,
          onPressed: () => widget.done((
            name: _name.text,
            speaks: [..._speaks.difference(_learns)],
            goals: {for (final code in _learns) code: _levels[code]!},
            topics: [..._likes],
            adult: _adult,
          ), _code.text.trim()),
        ),
      ],
    );
  }
}

class ChatScreen extends StatefulWidget {
  const ChatScreen({super.key, required this.session, required this.chat, required this.names});

  final Session session;
  final Chat chat;
  final Map<String, String> names;

  @override
  State<ChatScreen> createState() => _ChatScreenState();
}

class _ChatScreenState extends State<ChatScreen> with Working {
  static const _often = Duration(seconds: 5), _seldom = Duration(seconds: 20);
  static const _longest = 60;

  final _text = TextEditingController(), _why = TextEditingController();
  final _messages = <Message>[];
  Timer? _timer;
  bool _loaded = false, _over = false, _more = false, _reading = false;

  /// Calls are possible, the learner is choosing one, and the partner's call that rings.
  bool _calls = false, _choosing = false;
  Ring? _ring;

  /// How often in a row nothing new was there.
  int _quiet = 0;

  /// Stays until the message has arrived, so that trying again does not send it twice.
  (String text, String key)? _sending;
  List<Line>? _ideas;
  TextFeedback? _checked;
  String? _reason;

  /// How many seconds the recording is long by now, while there is one.
  int? _seconds;
  Timer? _counting;
  _Draft? _draft;

  /// What was fetched stays until the chat is closed.
  final _sounds = <int, Uint8List>{};

  /// The message that is playing now, or 0 for the draft.
  int? _playing;
  late final _life = AppLifecycleListener(onHide: _stopRecording);

  Person get _person => widget.chat.person;
  Session get _session => widget.session;

  @override
  void initState() {
    super.initState();
    _life;
    unawaited(_look());
  }

  @override
  void dispose() {
    _timer?.cancel();
    _counting?.cancel();
    _life.dispose();
    if (_seconds != null) unawaited(_session.sounds.finish());
    if (_playing != null) unawaited(_session.sounds.stop());
    _text.dispose();
    _why.dispose();
    super.dispose();
  }

  /// Reads what is new, and looks again soon. While nobody writes it looks less often.
  Future<void> _look() async {
    _timer?.cancel();
    if (_reading) return;
    _reading = true;
    try {
      final state = WidgetsBinding.instance.lifecycleState;
      if (state == null || state == AppLifecycleState.resumed) await _read();
    } on ApiException catch (error) {
      if (!mounted) return;
      if (error.code == 'partner_gone') {
        setState(() => _over = true);
        return;
      }
      if (!_loaded) say(error.message);
    } finally {
      _reading = false;
      if (mounted && !_over) _timer = Timer(_quiet < 24 ? _often : _seldom, _look);
    }
  }

  Future<void> _read() async {
    final read = await _session.chat(_person.id, after: _messages.lastOrNull?.id ?? 0);
    if (!mounted) return;
    final news = read.messages, call = read.call;
    _quiet = news.isEmpty && call == null ? _quiet + 1 : 0;
    // The learner's own call has its own page. One that is left over ends by itself.
    final ring = call == null || call.mine || call.answered ? null : call;
    final calls = read.calls && _session.newLine != null;
    if (news.isNotEmpty || !_loaded || ring != null || _ring != null || calls != _calls) {
      setState(() {
        _loaded = true;
        _calls = calls;
        _ring = calls ? ring : null;
        _messages.addAll(news);
      });
    }
    final here = ModalRoute.of(context)?.isCurrent ?? false;
    if (_ring != null && here && _seconds == null && _playing == null) {
      _session.sounds.play([() async => chime()]).ignore();
    }
  }

  void _send() {
    final text = _text.text.trim();
    if (text.isEmpty) return;
    if (_sending?.$1 != text) _sending = (text, Store.newId());
    unawaited(
      run(() async {
        await _session.sendMessage(_person.id, key: _sending!.$2, text: text);
        _sending = null;
        _text.clear();
        _checked = null;
        _ideas = null;
        _quiet = 0;
        await _look();
        return null;
      }),
    );
  }

  Future<void> _record() async {
    _playing = null;
    final started = await _session.sounds.record();
    if (!mounted) {
      if (started) await _session.sounds.finish();
      return;
    }
    if (!started) return say('Allow the microphone in the settings of this device first.');
    setState(() {
      note = null;
      _ideas = null;
      _checked = null;
      _seconds = 0;
    });
    _counting = Timer.periodic(const Duration(seconds: 1), (_) {
      setState(() => _seconds = _seconds! + 1);
      if (_seconds! >= _longest) unawaited(_stopRecording());
    });
  }

  Future<void> _stopRecording({bool keep = true}) async {
    if (_seconds == null) return;
    _counting?.cancel();
    setState(() => _seconds = null);
    final spoken = await _session.sounds.finish();
    if (!mounted || !keep) return;
    if (spoken == null || spoken.length < const Duration(seconds: 1)) {
      return say('That was too short. Press the microphone, speak, then press stop.');
    }
    final sound = pack(spoken.wav);
    if (sound == null) return say('This recording could not be used. Please record it again.');
    setState(() => _draft = (sound: sound, length: spoken.length, key: Store.newId()));
  }

  void _sendRecording() => run(() async {
    final draft = _draft!;
    if (_playing == 0) await _session.sounds.stop();
    await _session.sendRecording(
      _person.id,
      key: draft.key,
      sound: draft.sound,
      length: draft.length,
    );
    _draft = null;
    _quiet = 0;
    await _look();
    return null;
  });

  /// Plays a voice message, or the draft for 0. The same again stops it.
  Future<void> _play(int id) async {
    final sounds = _session.sounds;
    if (_playing == id) {
      setState(() => _playing = null);
      return sounds.stop();
    }
    setState(() {
      _playing = id;
      note = null;
    });
    String? problem;
    try {
      final small = id == 0
          ? _draft!.sound
          : _sounds[id] ??= await _session.recording(_person.id, id);
      if (!mounted || _playing != id) return;
      final wav = unpack(small);
      if (wav == null) {
        problem = 'This recording cannot be played.';
      } else {
        await sounds.play([() async => wav]);
      }
    } on ApiException catch (error) {
      problem = error.message;
    }
    if (!mounted || _playing != id) return;
    setState(() => _playing = null);
    if (problem != null) say(problem);
  }

  Future<void> _call({required bool video, required bool answer}) async {
    await _stopRecording();
    if (!mounted) return;
    if (_playing != null) await _session.sounds.stop();
    if (!mounted) return;
    setState(() {
      _choosing = false;
      _playing = _ring = note = null;
    });
    final report = await Navigator.of(context).push<bool>(
      MaterialPageRoute(
        builder: (_) =>
            CallScreen(session: _session, person: _person, video: video, answer: answer),
      ),
    );
    if (!mounted) return;
    setState(() => _more = report ?? false);
    _quiet = 0;
    await _look();
  }

  void _refuse() => run(() async {
    await _session.hangUp(_person.id);
    _ring = null;
    await _session.sounds.stop();
    return null;
  });

  void _suggest() => run(() async {
    _checked = null;
    _ideas = await _session.openers(_person.topics);
    return null;
  });

  void _check() => run(() async {
    if (_text.text.trim().isEmpty) return 'Write something first.';
    _ideas = null;
    _checked = await _session.checkDraft(_text.text.trim());
    return null;
  });

  void _end(Future<void> Function() work) => run(() async {
    final navigator = Navigator.of(context);
    await work();
    _timer?.cancel();
    navigator.pop();
    return null;
  });

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context), small = Theme.of(context).textTheme.bodySmall;
    final tall = MediaQuery.sizeOf(context).height;
    return Scaffold(
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 680),
            child: Column(
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 18, 20, 10),
                  child: Row(
                    children: [
                      const LeaveButton(label: 'Back'),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Text(
                          _person.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: display(24, color: p.ink),
                        ),
                      ),
                      if (_calls && !_over) ...[
                        Tappable(
                          onTap: () {
                            unawaited(_stopRecording());
                            setState(() {
                              _choosing = !_choosing;
                              _more = false;
                            });
                          },
                          button: true,
                          label: 'Call',
                          radius: 13,
                          child: IconTile(
                            _choosing ? Icons.expand_less_rounded : Icons.call_rounded,
                            color: p.mint,
                          ),
                        ),
                        const SizedBox(width: 8),
                      ],
                      Tappable(
                        onTap: () {
                          unawaited(_stopRecording());
                          setState(() {
                            _more = !_more;
                            _choosing = false;
                          });
                        },
                        button: true,
                        label: 'Block or report',
                        radius: 13,
                        child: IconTile(
                          _more ? Icons.expand_less_rounded : Icons.shield_outlined,
                          color: p.rose,
                        ),
                      ),
                    ],
                  ),
                ),
                Expanded(
                  child: _more
                      ? SingleChildScrollView(
                          padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
                          child: _safety(context),
                        )
                      : _choosing
                      ? SingleChildScrollView(
                          padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
                          child: _callChoice(context),
                        )
                      : ListView(
                          // The newest is at the bottom and in sight.
                          reverse: true,
                          padding: const EdgeInsets.fromLTRB(20, 8, 20, 12),
                          children: [
                            if (!_loaded && !_over) const Center(child: Text('Loading')),
                            for (final (n, m) in _messages.indexed.toList().reversed)
                              _Bubble(
                                m,
                                newDay: n == 0 || !_sameDay(_messages[n - 1].at, m.at),
                                playing: _playing == m.id,
                                // The microphone would hear it too.
                                onPlay: _seconds == null ? () => _play(m.id) : null,
                              ),
                            Padding(
                              padding: const EdgeInsets.only(bottom: 10),
                              child: Text(
                                '${_about(_person, widget.names)} Take turns: half in your '
                                'language, half in theirs. Never send money, your address or '
                                'passwords.',
                                style: small,
                              ),
                            ),
                          ],
                        ),
                ),
                if (_over)
                  const Padding(
                    padding: EdgeInsets.fromLTRB(20, 0, 20, 20),
                    child: Note('This chat is over.'),
                  )
                else if (_ring case final ring? when !_more)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
                    child: _ringing(context, ring),
                  )
                else if (!_more && !_choosing)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
                    child: Column(
                      children: [
                        ConstrainedBox(
                          constraints: BoxConstraints(maxHeight: tall * .32),
                          child: SingleChildScrollView(child: _help(context)),
                        ),
                        const SizedBox(height: 10),
                        if (_seconds case final seconds?)
                          _recorder(context, seconds)
                        else if (_draft case final draft?)
                          _ready(context, draft)
                        else
                          _field(context),
                      ],
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  static bool _sameDay(DateTime a, DateTime b) =>
      a.year == b.year && a.month == b.month && a.day == b.day;

  Widget _callChoice(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Text('Call ${_person.name}', style: display(22, color: Palette.of(context).ink)),
      const SizedBox(height: 6),
      Text(
        'It rings for a minute, and only while ${_person.name} has this chat open. Agree on a time '
        'first. A call can be 30 minutes long.',
      ),
      const SizedBox(height: 12),
      AditokButton(
        'Voice call',
        look: ButtonLook.learn,
        busy: busy,
        onPressed: () => _call(video: false, answer: false),
      ),
      const SizedBox(height: 10),
      AditokButton('Video call', busy: busy, onPressed: () => _call(video: true, answer: false)),
      const SizedBox(height: 12),
      Text(
        'Only a video call turns your camera on, and you can turn it off at any time. Aditok does '
        'not record calls, but the other one could. Calls run through the company LiveKit in the '
        'USA and are encrypted on the way there, not from end to end.',
        style: Theme.of(context).textTheme.bodySmall,
      ),
    ],
  );

  Widget _ringing(BuildContext context, Ring ring) => Panel(
    color: Palette.of(context).sky,
    raised: true,
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('${_person.name} is calling${ring.video ? ' with video' : ''}.'),
        const SizedBox(height: 12),
        AditokButton(
          'Answer',
          look: ButtonLook.learn,
          busy: busy,
          onPressed: () => _call(video: false, answer: true),
        ),
        const SizedBox(height: 10),
        AditokButton('Not now', busy: busy, onPressed: _refuse),
        const SizedBox(height: 10),
        Text(
          'Your camera stays off until you turn it on.',
          style: Theme.of(context).textTheme.bodySmall,
        ),
      ],
    ),
  );

  Widget _recorder(BuildContext context, int seconds) => Panel(
    child: Row(
      children: [
        Expanded(
          child: Text(
            'Recording ${_clock(Duration(seconds: seconds))} of ${_clock(const Duration(seconds: _longest))}',
          ),
        ),
        Tappable(
          onTap: () => _stopRecording(keep: false),
          button: true,
          label: 'Discard',
          radius: 13,
          child: IconTile(Icons.close_rounded, color: Palette.of(context).rose),
        ),
        const SizedBox(width: 10),
        RoundButton(Icons.stop_rounded, label: 'Stop', size: 52, onTap: _stopRecording),
      ],
    ),
  );

  Widget _ready(BuildContext context, _Draft draft) => Panel(
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            _PlayButton(
              playing: _playing == 0,
              length: draft.length,
              onTap: busy ? null : () => _play(0),
            ),
            const Spacer(),
            Tappable(
              onTap: busy
                  ? null
                  : () {
                      if (_playing == 0) unawaited(_play(0));
                      setState(() => _draft = null);
                    },
              button: true,
              label: 'Discard',
              radius: 13,
              child: IconTile(Icons.close_rounded, color: Palette.of(context).rose),
            ),
            const SizedBox(width: 10),
            RoundButton(
              Icons.arrow_upward_rounded,
              label: 'Send',
              size: 52,
              onTap: busy ? null : _sendRecording,
            ),
          ],
        ),
        const SizedBox(height: 6),
        Text(
          'Listen before you send it. It is kept for 30 days at most.',
          style: Theme.of(context).textTheme.bodySmall,
        ),
      ],
    ),
  );

  Widget _field(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Row(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          Expanded(
            child: TextField(
              controller: _text,
              minLines: 1,
              maxLines: 4,
              maxLength: 1000,
              textCapitalization: TextCapitalization.sentences,
              decoration: field(Palette.of(context), 'Write to ${_person.name}'),
            ),
          ),
          const SizedBox(width: 10),
          ValueListenableBuilder(
            valueListenable: _text,
            builder: (context, text, _) => text.text.trim().isEmpty
                ? RoundButton(
                    Icons.mic_none_rounded,
                    label: 'Record a voice message',
                    size: 52,
                    onTap: busy || !_loaded ? null : _record,
                  )
                : RoundButton(
                    Icons.arrow_upward_rounded,
                    label: 'Send',
                    size: 52,
                    onTap: busy || !_loaded ? null : _send,
                  ),
          ),
        ],
      ),
      if (_session.can.mara)
        Padding(
          padding: const EdgeInsets.only(top: 8),
          child: Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              Choice(
                'What can I write?',
                chosen: _ideas != null,
                onTap: () => busy
                    ? null
                    : _ideas != null
                    ? setState(() => _ideas = null)
                    : _suggest(),
              ),
              Choice(
                'Check my ${_session.study.name}',
                chosen: _checked != null,
                onTap: () => busy
                    ? null
                    : _checked != null
                    ? setState(() => _checked = null)
                    : _check(),
              ),
            ],
          ),
        ),
    ],
  );

  /// What Mara suggests or found. She gets the topics or the learner's own draft, never what the
  /// partner wrote.
  Widget _help(BuildContext context) {
    final p = Palette.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (busy) const Note('One moment'),
        if (note != null) Note(key: noted, note!),
        if (_ideas case final ideas?)
          Panel(
            color: p.lilac,
            child: Rows([
              for (final idea in ideas)
                IconRow(
                  tile: IconTile(Icons.lightbulb_outline_rounded, color: p.card),
                  title: idea.target,
                  detail: idea.meaning,
                  onTap: () => setState(() {
                    _text.text = idea.target;
                    _ideas = null;
                  }),
                ),
            ]),
          ),
        if (_checked case final checked?)
          if (!checked.known)
            const Note(
              'Not enough AI models could answer, so this was not checked. Try again in a few '
              'minutes.',
            )
          else if (checked.corrections.isEmpty)
            const Note('Nothing that two AI models agree on. Mistakes can still be there.')
          else
            for (final correction in checked.corrections)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Panel(child: CorrectionText(correction, size: 20, verb: 'You wrote')),
              ),
      ],
    );
  }

  Widget _safety(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Text('Block', style: display(22, color: Palette.of(context).ink)),
      const SizedBox(height: 6),
      Text(
        'Ends this chat and deletes it for both. You will never see each other here again. '
        '${_person.name} only sees that the chat is over.',
      ),
      const SizedBox(height: 12),
      AditokButton(
        'Block ${_person.name}',
        look: ButtonLook.speak,
        busy: busy,
        onPressed: () => _end(() => _session.answerPerson(_person.id, yes: false)),
      ),
      const SubHeading('Report'),
      const Text(
        'The people who run Aditok read the report and the last 50 messages, hear what this person '
        'said in them, and can shut somebody out. It also blocks. In danger, call the police: a report is not read at once.',
      ),
      const SizedBox(height: 12),
      Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          for (final MapEntry(key: reason, value: label) in _reasons.entries)
            Choice(label, chosen: reason == _reason, onTap: () => setState(() => _reason = reason)),
        ],
      ),
      const SizedBox(height: 12),
      TextField(
        controller: _why,
        minLines: 2,
        maxLines: 5,
        maxLength: 1000,
        decoration: field(Palette.of(context), 'What happened? You can leave this empty'),
      ),
      const SizedBox(height: 12),
      AditokButton(
        'Report and block',
        look: ButtonLook.speak,
        busy: busy,
        onPressed: () => _reason == null
            ? say('Choose a reason first.')
            : _end(
                () => _session.reportPerson(_person.id, reason: _reason!, note: _why.text.trim()),
              ),
      ),
      if (note != null) Note(key: noted, note!),
    ],
  );
}

/// Play or stop, with the length beside it.
class _PlayButton extends StatelessWidget {
  const _PlayButton({required this.playing, required this.length, required this.onTap});

  final bool playing;
  final Duration length;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      RoundButton(
        playing ? Icons.stop_rounded : Icons.play_arrow_rounded,
        label: playing ? 'Stop playing' : 'Play, ${_clock(length)}',
        size: 44,
        onTap: onTap,
      ),
      const SizedBox(width: 10),
      ExcludeSemantics(child: Text(_clock(length))),
    ],
  );
}

class _Bubble extends StatelessWidget {
  const _Bubble(this.message, {required this.newDay, required this.playing, required this.onPlay});

  final bool playing;
  final VoidCallback? onPlay;

  final Message message;
  final bool newDay;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context), small = Theme.of(context).textTheme.bodySmall;
    final at = message.at;
    String two(int n) => '$n'.padLeft(2, '0');
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (newDay)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: Text(
              '${at.day} ${monthNames[at.month - 1]}',
              textAlign: TextAlign.center,
              style: small,
            ),
          ),
        Padding(
          padding: EdgeInsets.only(
            bottom: 10,
            left: message.mine ? 44 : 0,
            right: message.mine ? 0 : 44,
          ),
          child: Align(
            alignment: message.mine ? Alignment.centerRight : Alignment.centerLeft,
            child: Container(
              padding: const EdgeInsets.fromLTRB(14, 10, 14, 8),
              decoration: BoxDecoration(
                color: message.mine ? p.mint : p.paper,
                border: Border.all(color: p.ink, width: 2),
                borderRadius: BorderRadius.circular(18),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (message.spoken case final length?)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 4),
                      child: _PlayButton(playing: playing, length: length, onTap: onPlay),
                    )
                  else
                    SelectableText(message.text, textDirection: directionOf(message.text)),
                  Text(
                    '${message.mine ? 'You, ' : ''}${two(at.hour)}:${two(at.minute)}',
                    style: small!.copyWith(fontSize: 12),
                  ),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }
}
