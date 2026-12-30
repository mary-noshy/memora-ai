import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';

import '../app.dart';

const maxUpload = 25000000; // Groq's free plan limit for one file

typedef Setup = ({String spoken, bool keepAudio});

/// Asked before every recording or upload. Nothing starts until the participants box is ticked.
class SetupSheet extends StatefulWidget {
  const SetupSheet({super.key, required this.workspaceName, required this.upload});
  final String workspaceName;
  final bool upload;
  @override
  State<SetupSheet> createState() => _SetupSheetState();
}

class _SetupSheetState extends State<SetupSheet> {
  String _spoken = 'mixed';
  bool _keep = false, _informed = false;

  @override
  Widget build(BuildContext context) => SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, spacing: 12, children: [
            Text(widget.upload ? context.t('Upload a recording', 'ارفع تسجيل') : context.t('New recording', 'تسجيل جديد'), style: context.type.headlineSmall),
            Text(context.t('Saved in: ${widget.workspaceName}', 'هيتحفظ في: ${widget.workspaceName}')),
            Text(context.t('What will people speak?', 'الكلام هيكون بإيه؟'), style: context.type.titleSmall),
            Wrap(spacing: 8, children: [
              for (final (value, label) in [
                ('mixed', context.t('Arabic + English', 'عربي + إنجليزي')),
                ('english', context.t('English only', 'إنجليزي بس')),
                ('auto', context.t('Other', 'لغة تانية')),
              ])
                ChoiceChip(label: Text(label), selected: _spoken == value, onSelected: (_) => setState(() => _spoken = value)),
            ]),
            SwitchListTile(
              contentPadding: EdgeInsets.zero, value: _keep, onChanged: (v) => setState(() => _keep = v),
              title: Text(context.t('Keep the audio', 'احتفظ بالصوت')),
              subtitle: Text(context.t('Off: audio is deleted once the text is ready.', 'مقفول: الصوت بيتمسح أول ما النص يجهز.')),
            ),
            CheckboxListTile(
              contentPadding: EdgeInsets.zero, value: _informed, onChanged: (v) => setState(() => _informed = v!),
              title: Text(context.t('Everyone in this conversation knows it is recorded', 'كل اللي في المحادثة عارفين إنها بتتسجل')),
            ),
            FilledButton.icon(
              onPressed: _informed ? () => Navigator.pop<Setup>(context, (spoken: _spoken, keepAudio: _keep)) : null,
              icon: Icon(widget.upload ? Icons.upload_file : Icons.mic),
              label: Text(widget.upload ? context.t('Choose file', 'اختار ملف') : context.t('Start recording', 'ابدأ التسجيل')),
            ),
          ]),
        ),
      );
}

Future<Setup?> _ask(BuildContext context, bool upload) => showModalBottomSheet<Setup>(
      context: context, isScrollControlled: true, showDragHandle: true,
      builder: (_) => SetupSheet(workspaceName: app.workspace!.name, upload: upload),
    );

Future<void> startRecording(BuildContext context) async {
  if (!app.recorder.active) {
    final s = await _ask(context, false);
    if (s == null || !context.mounted) return;
    try {
      final ok = await app.recorder.start(
        userId: app.repo.userId, workspaceId: app.workspace!.id, spoken: s.spoken, keepAudio: s.keepAudio,
        notice: context.t('Recording a conversation', 'بيتم تسجيل محادثة'),
      );
      if (!context.mounted) return;
      if (!ok) {
        return context.say(context.t('Allow the microphone for MEMORA AI in your phone settings.', 'اسمح بالميكروفون لـ MEMORA AI من إعدادات الموبايل.'));
      }
    } on Object {
      if (context.mounted) context.say(context.t('Could not start the microphone. Another app may be using it.', 'الميكروفون ماشتغلش. ممكن تطبيق تاني بيستخدمه.'));
      return;
    }
  }
  if (context.mounted) await Navigator.push(context, MaterialPageRoute<void>(builder: (_) => const RecordScreen()));
}

Future<void> uploadRecording(BuildContext context) async {
  final ws = app.workspace!.id, user = app.repo.userId;
  final s = await _ask(context, true);
  if (s == null) return;
  try {
    final f = await FilePicker.pickFile(
        type: FileType.custom, allowedExtensions: const ['mp3', 'm4a', 'mp4', 'wav', 'ogg', 'webm', 'flac']);
    if (f == null) return;
    final size = await f.xFile.length();
    if (size > maxUpload) {
      if (context.mounted) context.say(context.t('This file is over 25 MB. Choose a shorter or compressed recording.', 'الملف أكبر من 25 ميجا. اختار تسجيل أقصر أو مضغوط.'));
      return;
    }
    final d = app.outbox.create(
        userId: user, workspaceId: ws, source: 'upload', spoken: s.spoken, keepAudio: s.keepAudio,
        title: f.name.replaceFirst(RegExp(r'\.[^.]+$'), ''));
    final name = '0.${(f.extension ?? 'm4a').toLowerCase()}';
    try {
      final out = File('${d.dir.path}/$name').openWrite();
      await out.addStream(f.xFile.openRead());
      await out.close();
    } on Object {
      app.outbox.discard(d);
      rethrow;
    }
    d.meta
      ..['parts'] = [{'name': name, 'offset': 0}]
      ..['finished'] = true;
    d.save();
    await app.outbox.sync();
  } on Object {
    if (context.mounted) context.sayFailed();
  }
}

class RecordScreen extends StatelessWidget {
  const RecordScreen({super.key});

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: app.recorder,
        builder: (context, _) {
          final r = app.recorder;
          Future<void> end({required bool discard}) async {
            if (discard && !await confirm(context, title: context.t('Discard this recording?', 'تمسح التسجيل ده؟'),
                body: context.t('It cannot be recovered.', 'مش هينفع يرجع تاني.'), action: context.t('Discard', 'امسح'))) {
              return;
            }
            await r.stop(discard: discard);
            if (context.mounted) Navigator.pop(context);
          }

          return Scaffold(
            appBar: AppBar(title: Text(app.workspace?.name ?? '')),
            body: SafeArea(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Column(children: [
                  const Spacer(),
                  Text(!r.active ? context.t('Recording ended', 'التسجيل خلص')
                          : r.paused ? context.t('Paused', 'متوقف مؤقتا') : context.t('Recording', 'بيسجل'),
                      style: context.type.titleMedium?.copyWith(color: r.active && !r.paused ? context.colors.error : null)),
                  Text(clock(r.elapsed), textDirection: TextDirection.ltr,
                      style: context.type.displayLarge?.copyWith(fontFeatures: const [FontFeature.tabularFigures()])),
                  const SizedBox(height: 24),
                  Semantics(
                    label: context.t('Microphone level', 'مستوى الصوت'),
                    child: LinearProgressIndicator(value: r.paused ? 0 : r.loudness, minHeight: 10, borderRadius: BorderRadius.circular(5)),
                  ),
                  const SizedBox(height: 16),
                  Text(context.t('You can lock the phone or use other apps. Recording continues.', 'تقدر تقفل الموبايل أو تستخدم تطبيقات تانية. التسجيل هيكمل.'), textAlign: TextAlign.center),
                  const Spacer(),
                  if (r.active) ...[
                    FilledButton.icon(
                      style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(60)),
                      onPressed: () => end(discard: false), icon: const Icon(Icons.stop), label: Text(context.t('Finish and save', 'خلص واحفظ')),
                    ),
                    const SizedBox(height: 10),
                    OutlinedButton.icon(
                      style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(52)),
                      onPressed: r.togglePause, icon: Icon(r.paused ? Icons.play_arrow : Icons.pause),
                      label: Text(r.paused ? context.t('Resume', 'كمل') : context.t('Pause', 'وقف مؤقتا')),
                    ),
                    TextButton(onPressed: () => end(discard: true), child: Text(context.t('Discard', 'امسح'))),
                  ] else
                    FilledButton(onPressed: () => Navigator.pop(context), child: Text(context.t('Done', 'تمام'))),
                ]),
              ),
            ),
          );
        },
      );
}
