import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../api.dart';
import '../parts.dart';
import '../session.dart';
import '../theme.dart';
import 'shell.dart';

class ProfileScreen extends StatefulWidget {
  const ProfileScreen({super.key, required this.session, required this.wide});

  final Session session;
  final bool wide;

  @override
  State<ProfileScreen> createState() => _ProfileScreenState();
}

class _ProfileScreenState extends State<ProfileScreen> {
  String? _note;
  bool _asking = false, _busy = false;

  Future<void> _run(Future<String?> Function() work) async {
    setState(() {
      _busy = true;
      _note = null;
    });
    String? note;
    try {
      note = await work();
    } on ApiException catch (error) {
      note = error.message;
    }
    if (mounted) {
      setState(() {
        _busy = false;
        _note = note;
      });
    }
  }

  Future<String?> _copy() async {
    final data = await widget.session.export();
    await Clipboard.setData(ClipboardData(text: const JsonEncoder.withIndent('  ').convert(data)));
    return 'Copied. Paste it into any text file to keep it.';
  }

  Future<String?> _delete() async {
    await widget.session.deleteAccount();
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final session = widget.session;
    final dark = Theme.of(context).brightness == Brightness.dark;
    return AreaPage(
      wide: widget.wide,
      children: [
        Headline('Yours to ', 'decide', '.', size: widget.wide ? 46 : 34),
        const SizedBox(height: 18),
        Panel(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
          child: Toggle(label: 'Dark mode', on: dark, onChanged: session.setDark),
        ),
        const SizedBox(height: 18),
        IconRow(
          tile: IconTile(Icons.copy_all_outlined, color: p.sky),
          title: 'Copy my data',
          detail: 'Everything Aditok holds about you',
          onTap: _busy ? null : () => _run(_copy),
        ),
        const DashedLine(),
        IconRow(
          tile: IconTile(Icons.delete_outline_rounded, color: p.rose),
          title: 'Delete my account',
          detail: 'Your answers and progress go with it',
          onTap: _busy ? null : () => setState(() => _asking = true),
        ),
        if (_asking)
          Padding(
            padding: const EdgeInsets.only(top: 12),
            child: Panel(
              color: p.rose,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'Delete everything? This cannot be undone.',
                    style: TextStyle(fontWeight: FontWeight.w700),
                  ),
                  const SizedBox(height: 14),
                  AditokButton('Keep my account', onPressed: () => setState(() => _asking = false)),
                  const SizedBox(height: 10),
                  AditokButton(
                    'Delete for good',
                    look: ButtonLook.speak,
                    busy: _busy,
                    onPressed: () => _run(_delete),
                  ),
                ],
              ),
            ),
          ),
        if (_note != null)
          Padding(
            padding: const EdgeInsets.only(top: 14),
            child: Semantics(
              liveRegion: true,
              child: Panel(color: p.paper, radius: 16, child: Text(_note!)),
            ),
          ),
      ],
    );
  }
}
