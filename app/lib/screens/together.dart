import 'package:flutter/foundation.dart' show SynchronousFuture;
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../api.dart';
import '../parts.dart';
import '../session.dart';
import '../theme.dart';
import 'nav.dart';

/// `ABCDEFGH` as `ABCD EFGH`, which is easier to read out and to copy by hand.
String inGroups(String code, int size) => [
  for (var i = 0; i < code.length; i += size)
    code.substring(i, i + size > code.length ? code.length : i + size),
].join(' ');

/// Runs what a button starts, and says what went wrong.
mixin Working<T extends StatefulWidget> on State<T> {
  bool busy = false;
  String? note;
  final noted = GlobalKey();

  Future<void> run(Future<String?> Function() work) async {
    setState(() {
      busy = true;
      note = null;
    });
    String? said;
    try {
      said = await work();
    } on ApiException catch (error) {
      said = error.message;
    }
    if (mounted) {
      setState(() => busy = false);
      say(said);
    }
  }

  /// Shows [words] and moves the page there, because they may be far from the button.
  void say(String? words) {
    setState(() => note = words);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (noted.currentContext case final BuildContext place when place.mounted) {
        Scrollable.ensureVisible(
          place,
          alignment: 0.5,
          duration: const Duration(milliseconds: 200),
        );
      }
    });
  }
}

/// A code to type on another device or to give to a friend.
class _Code extends StatelessWidget {
  const _Code(this.code, {required this.size});

  final String code;
  final int size;

  @override
  Widget build(BuildContext context) => Semantics(
    label: code.split('').join(' '),
    excludeSemantics: true,
    child: SelectableText(
      inGroups(code, size),
      style: const TextStyle(
        fontFamily: 'IBM Plex Mono',
        fontSize: 26,
        fontWeight: FontWeight.w500,
        letterSpacing: 1.5,
      ),
    ),
  );
}

class _EnterCode extends StatefulWidget {
  const _EnterCode({
    required this.hint,
    required this.label,
    required this.busy,
    required this.done,
  });

  final String hint, label;
  final bool busy;
  final ValueChanged<String> done;

  @override
  State<_EnterCode> createState() => _EnterCodeState();
}

class _EnterCodeState extends State<_EnterCode> {
  final _text = TextEditingController();

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  void _send() {
    if (_text.text.trim().isNotEmpty) widget.done(_text.text);
  }

  @override
  Widget build(BuildContext context) => Column(
    children: [
      TextField(
        controller: _text,
        autocorrect: false,
        textCapitalization: TextCapitalization.characters,
        decoration: field(Palette.of(context), widget.hint),
        onSubmitted: (_) => _send(),
      ),
      const SizedBox(height: 10),
      AditokButton(widget.label, look: ButtonLook.learn, busy: widget.busy, onPressed: _send),
    ],
  );
}

/// Friends and the exchange need sync, because what one writes has to get to the other.
class NeedsSync extends StatelessWidget {
  const NeedsSync(this.why, {super.key, required this.session, required this.after});

  final String why;
  final Session session;
  final VoidCallback after;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Text(why),
      const SizedBox(height: 14),
      AditokButton(
        'Turn on sync',
        look: ButtonLook.learn,
        onPressed: () async {
          await Nav.of(context).show(SyncScreen(session: session));
          after();
        },
      ),
    ],
  );
}

/// Shown before anything is sent: what is shared and what is not.
class _WhatIsShared extends StatelessWidget {
  const _WhatIsShared();

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return Panel(
      child: Column(
        children: [
          IconRow(
            tile: IconTile(Icons.cloud_outlined, color: p.sky),
            title: 'Copied to your other devices',
            detail:
                'Your name, settings, goals, answers, points, words, and the lessons and scenes '
                'made for you. The copy is in a database in Frankfurt.',
          ),
          const DashedLine(),
          IconRow(
            tile: IconTile(Icons.phonelink_lock_rounded, color: p.mint),
            title: 'Stays on this device',
            detail: 'Your conversations with Mara, what you write, and your AI keys.',
          ),
        ],
      ),
    );
  }
}

/// A new device that takes over from the learner's others.
class JoinScreen extends StatefulWidget {
  const JoinScreen({super.key, required this.session});

  final Session session;

  @override
  State<JoinScreen> createState() => _JoinScreenState();
}

class _JoinScreenState extends State<JoinScreen> with Working {
  void _join(String code) => run(() async {
    final navigator = Navigator.of(context);
    await widget.session.joinSync(code);
    navigator.popUntil((route) => route.isFirst);
    return null;
  });

  @override
  Widget build(BuildContext context) => TaskPage(
    children: [
      const Headline('Go on where you ', 'stopped', '.'),
      const SizedBox(height: 12),
      const Text(
        'On your other device, open Profile, then Phone and computer, then Add a device. It shows '
        'a code. If you have no other device any more, use your recovery code.',
      ),
      const SizedBox(height: 18),
      _EnterCode(hint: 'The code', label: 'Bring my progress here', busy: busy, done: _join),
      if (note != null) Note(key: noted, note!),
      const SizedBox(height: 18),
      const _WhatIsShared(),
    ],
  );
}

class SyncScreen extends StatefulWidget {
  const SyncScreen({super.key, required this.session});

  final Session session;

  @override
  State<SyncScreen> createState() => _SyncScreenState();
}

class _SyncScreenState extends State<SyncScreen> with Working {
  late Future<Json> _status = widget.session.together();
  String? _invited, _recovery;
  bool _ending = false;

  /// Does something and shows how things are afterwards.
  void _do(Future<String?> Function() work) => run(() async {
    try {
      return await work();
    } finally {
      // At once, so that what is new is there when the page moves to it.
      _status = SynchronousFuture(await widget.session.together());
    }
  });

  void _start() => _do(() async {
    _recovery = await widget.session.startSync();
    return null;
  });

  void _join(String code) => run(() async {
    final navigator = Navigator.of(context);
    await widget.session.joinSync(code);
    navigator.popUntil((route) => route.isFirst);
    return null;
  });

  void _invite() => _do(() async {
    _invited = await widget.session.inviteDevice();
    return null;
  });

  void _newRecovery() => _do(() async {
    _recovery = await widget.session.newRecovery();
    return null;
  });

  void _now() => _do(() async {
    await widget.session.syncNow();
    return 'Your devices are the same now.';
  });

  void _leave({required bool everything}) => _do(() async {
    await widget.session.leaveSync(everything: everything);
    _ending = false;
    _invited = _recovery = null;
    return everything
        ? 'The copy is deleted, and after 14 days also from our nightly backups. What is on this '
              'device stays.'
        : 'This device no longer takes part. What is on it stays.';
  });

  static String _when(String? time) {
    if (time == null) return 'Not yet';
    final past = DateTime.now().difference(DateTime.parse(time).toLocal());
    return switch (past.inMinutes) {
      < 1 => 'Just now',
      final m && < 60 => '${count(m, 'minute')} ago',
      final m && < 1440 => '${count(m ~/ 60, 'hour')} ago',
      final m => '${count(m ~/ 1440, 'day')} ago',
    };
  }

  @override
  Widget build(BuildContext context) => TaskPage(
    children: [
      const Headline('Phone and ', 'computer', '.'),
      const SizedBox(height: 12),
      const Text(
        'Learn on one device and go on with the other. Everything also works without internet and '
        'is passed on later.',
      ),
      const SizedBox(height: 18),
      Loaded(
        future: _status,
        retry: () => setState(() {
          _status = widget.session.together();
        }),
        builder: (context, status) => Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: status['on'] ? _on(context, status) : _off(context),
        ),
      ),
      if (note != null) Note(key: noted, note!),
    ],
  );

  List<Widget> _off(BuildContext context) => [
    const _WhatIsShared(),
    const SizedBox(height: 18),
    AditokButton('Start sync', look: ButtonLook.learn, busy: busy, onPressed: _start),
    const SubHeading('Is it on already on another device?'),
    const Text('Choose Add a device there, and type the code here.'),
    const SizedBox(height: 10),
    _EnterCode(hint: 'The code', label: 'Join', busy: busy, done: _join),
  ];

  List<Widget> _on(BuildContext context, Json status) {
    final p = Palette.of(context);
    final int waiting = status['waiting'];
    return [
      if (_recovery != null) ...[
        Panel(
          key: note == null ? noted : null, // or it is out of sight on a small screen
          color: p.rose,
          raised: true,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('Write this down', style: display(22, color: p.ink)),
              const SizedBox(height: 6),
              const Text(
                'This recovery code brings everything back if you lose your devices. Aditok shows '
                'it only now. Nobody can look it up for you.',
              ),
              const SizedBox(height: 12),
              _Code(_recovery!, size: 5),
              const SizedBox(height: 12),
              AditokButton(
                'I have written it down',
                onPressed: () => setState(() => _recovery = null),
              ),
            ],
          ),
        ),
        const SizedBox(height: 16),
      ],
      Panel(
        color: p.mint,
        child: Column(
          children: [
            IconRow(
              tile: IconTile(Icons.sync_rounded, color: p.card),
              title: count(status['devices'], 'device'),
              detail:
                  'Last sync: ${_when(status['synced_at'])}'
                  '${waiting == 0 ? '' : '. ${count(waiting, 'change')} still to send'}',
            ),
            const SizedBox(height: 10),
            AditokButton('Sync now', busy: busy, onPressed: _now),
          ],
        ),
      ),
      const SizedBox(height: 16),
      if (_invited != null)
        Panel(
          raised: true,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text('Type this on the other device. It works once, for ten minutes.'),
              const SizedBox(height: 12),
              _Code(_invited!, size: 4),
              const SizedBox(height: 8),
              Text(
                'A new device asks for it on its first page, under I already use Aditok. One that '
                'is in use has it in Profile, under Phone and computer.',
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ],
          ),
        )
      else
        AditokButton('Add a device', look: ButtonLook.learn, onPressed: busy ? null : _invite),
      const SubHeading('More'),
      Rows([
        IconRow(
          tile: IconTile(Icons.password_rounded, color: p.sky),
          title: 'New recovery code',
          detail: 'The old one stops working',
          onTap: busy ? null : _newRecovery,
        ),
        IconRow(
          tile: IconTile(Icons.link_off_rounded, color: Palette.ochre),
          title: 'Stop on this device',
          detail: 'Your other devices go on',
          onTap: busy ? null : () => _leave(everything: false),
        ),
        IconRow(
          tile: IconTile(Icons.delete_outline_rounded, color: p.rose),
          title: 'Stop and delete the copy',
          detail: 'Ends sync, friends and the exchange on all devices',
          onTap: busy ? null : () => setState(() => _ending = true),
        ),
      ]),
      if (_ending)
        Padding(
          padding: const EdgeInsets.only(top: 12),
          child: Panel(
            color: p.rose,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'Delete the copy? Each device keeps what is on it now.',
                  style: TextStyle(fontWeight: FontWeight.w700),
                ),
                const SizedBox(height: 14),
                AditokButton('Keep it', onPressed: () => setState(() => _ending = false)),
                const SizedBox(height: 10),
                AditokButton(
                  'Delete the copy',
                  look: ButtonLook.speak,
                  busy: busy,
                  onPressed: () => _leave(everything: true),
                ),
              ],
            ),
          ),
        ),
    ];
  }
}

class FriendsScreen extends StatefulWidget {
  const FriendsScreen({super.key, required this.session});

  final Session session;

  @override
  State<FriendsScreen> createState() => _FriendsScreenState();
}

class _FriendsScreenState extends State<FriendsScreen> with Working {
  late Future<({Friends? friends})> _found = _load();
  late final _name = TextEditingController(text: widget.session.name);

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  /// Null while sync is off, because the points have to get from one learner to the other.
  Future<({Friends? friends})> _load() async =>
      (friends: (await widget.session.together())['on'] ? await widget.session.friends() : null);

  void _again() => setState(() {
    _found = _load();
  });

  void _do(Future<Friends> Function() work, [String? done]) => run(() async {
    final friends = await work();
    _found = Future.value((friends: friends));
    return done;
  });

  @override
  Widget build(BuildContext context) => TaskPage(
    children: [
      const Headline('You and your ', 'friends', '.'),
      const SizedBox(height: 18),
      Loaded(
        future: _found,
        retry: _again,
        builder: (context, found) => Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: switch (found.friends) {
            null => [
              NeedsSync(
                'To compare points with friends, turn on sync first. Both are free.',
                session: widget.session,
                after: () => mounted ? _again() : null,
              ),
            ],
            Friends(code: null) => _off(context),
            final friends => _on(context, friends),
          },
        ),
      ),
      if (note != null) Note(key: noted, note!),
    ],
  );

  List<Widget> _off(BuildContext context) => [
    const Text(
      'Friends who both say yes see two things of each other: this name and the points of this '
      'week. Nothing else, and nobody else.',
    ),
    const SizedBox(height: 14),
    TextField(
      controller: _name,
      maxLength: 40,
      decoration: field(Palette.of(context), 'The name your friends see'),
    ),
    const SizedBox(height: 10),
    AditokButton(
      'Turn on friends',
      look: ButtonLook.learn,
      busy: busy,
      onPressed: () => _do(() => widget.session.showToFriends(_name.text)),
    ),
  ];

  List<Widget> _on(BuildContext context, Friends friends) {
    final p = Palette.of(context), session = widget.session;
    final asking = [
      for (final f in friends.all)
        if (f.state == 'asks') f,
    ];
    final asked = [
      for (final f in friends.all)
        if (f.state == 'asked') f,
    ];
    void answer(Friend friend, {required bool yes}) =>
        _do(() => session.answerFriend(friend.id, yes: yes));
    return [
      for (final f in asking) ...[
        Panel(
          color: p.sky,
          raised: true,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('${f.name} wants to be your friend.'),
              const SizedBox(height: 12),
              AditokButton(
                'Yes',
                look: ButtonLook.learn,
                onPressed: busy ? null : () => answer(f, yes: true),
              ),
              const SizedBox(height: 10),
              AditokButton('No', onPressed: busy ? null : () => answer(f, yes: false)),
            ],
          ),
        ),
        const SizedBox(height: 14),
      ],
      Text('This week', style: display(24, color: p.ink)),
      const SizedBox(height: 6),
      Rows([
        for (final (n, x) in friends.ranked.indexed)
          IconRow(
            tile: IconTile(
              n == 0 && x.week > 0 ? Icons.emoji_events_outlined : Icons.person_outline_rounded,
              color: x.friend == null ? Palette.ochre : p.paper,
            ),
            title: x.friend == null ? '${x.name} (you)' : x.name,
            trailing: Pill(count(x.week, 'point'), color: n == 0 && x.week > 0 ? p.mint : null),
          ),
        for (final f in asked)
          IconRow(
            tile: IconTile(Icons.hourglass_empty_rounded, color: p.paper),
            title: f.name,
            detail: 'Has not answered yet',
          ),
      ]),
      const SizedBox(height: 4),
      Text('A new week begins on Monday.', style: Theme.of(context).textTheme.bodySmall),
      const SubHeading('Your code'),
      const Text('Give it to a friend. They type it in, and you say yes.'),
      const SizedBox(height: 10),
      Panel(
        child: Row(
          children: [
            Expanded(child: _Code(friends.code!, size: 4)),
            RoundButton(
              Icons.copy_rounded,
              label: 'Copy the code',
              onTap: () async {
                await Clipboard.setData(ClipboardData(text: friends.code!));
                if (mounted) say('Copied.');
              },
            ),
          ],
        ),
      ),
      const SubHeading('Add a friend'),
      _EnterCode(
        hint: "Your friend's code",
        label: 'Ask',
        busy: busy,
        done: (code) => _do(() => session.addFriend(code), 'Asked. Your friend has to say yes.'),
      ),
      const SubHeading('More'),
      Rows([
        for (final f in friends.all)
          if (f.state != 'asks')
            IconRow(
              tile: IconTile(Icons.person_remove_outlined, color: p.rose),
              title: 'Remove ${f.name}',
              onTap: busy ? null : () => answer(f, yes: false),
            ),
        IconRow(
          tile: IconTile(Icons.visibility_off_outlined, color: p.rose),
          title: 'Turn off friends',
          detail: 'You leave all lists, and your code stops working',
          onTap: busy ? null : () => _do(session.leaveFriends),
        ),
      ]),
    ];
  }
}
