import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../app.dart';
import '../config.dart';

class SettingsTab extends StatefulWidget {
  const SettingsTab({super.key});
  @override
  State<SettingsTab> createState() => _SettingsTabState();
}

class _SettingsTabState extends State<SettingsTab> {
  late Future<List<OAuthGrant>> _assistants = app.repo.assistants();
  bool _busy = false;

  Future<void> _try(Future<void> Function() action) async {
    setState(() => _busy = true);
    try { await action(); } on Object { if (mounted) context.sayFailed(); }
    if (mounted) setState(() => _busy = false);
  }

  /// Recordings still on the phone would be stranded by signing out, so say so first.
  Future<bool> _okToLeave() async {
    if (app.recorder.active) {
      context.say(context.t('Finish the current recording first.', 'خلص التسجيل الحالي الأول.'));
      return false;
    }
    return app.outbox.drafts(app.repo.userId).isEmpty || await confirm(context,
        title: context.t('Some recordings are not uploaded', 'فيه تسجيلات لسه ماترفعتش'),
        body: context.t('They stay on this phone and upload when you sign in here again.', 'هتفضل على الموبايل وتترفع لما تدخل تاني من هنا.'), action: context.t('Continue', 'كمل'));
  }

  Future<void> _deleteAccount() async {
    if (app.recorder.active) return context.say(context.t('Finish the current recording first.', 'خلص التسجيل الحالي الأول.'));
    if (!await confirm(context, title: context.t('Delete your account?', 'تمسح حسابك؟'),
        body: context.t('Every memory, task and workspace is deleted for good. This cannot be undone.', 'كل الذكريات والمهام ومساحات العمل هتتمسح نهائي ومش هترجع.'), action: context.t('Delete everything', 'امسح كل حاجة'))) {
      return;
    }
    final drafts = app.outbox.drafts(app.repo.userId);
    await _try(() async {
      await app.repo.deleteAccount();
      drafts.forEach(app.outbox.discard);
    });
  }

  @override
  Widget build(BuildContext context) => ListView(padding: const EdgeInsets.fromLTRB(16, 0, 16, 32), children: [
        _title(context.t('Language', 'اللغة')),
        Wrap(spacing: 8, children: [
          for (final (code, label) in [(null, context.t('Phone language', 'لغة الموبايل')), ('ar', 'العربية'), ('en', 'English')])
            ChoiceChip(label: Text(label), selected: app.locale?.languageCode == code, onSelected: (_) => app.setLanguage(code)),
        ]),
        _title(context.t('Privacy', 'الخصوصية')),
        SwitchListTile(
          contentPadding: EdgeInsets.zero, value: app.aiAllowed,
          onChanged: _busy ? null : (v) => _try(() => app.consent({'ai_processing': v})),
          title: Text(context.t('AI processing', 'معالجة الذكاء الاصطناعي')),
          subtitle: Text(context.t('Recordings are transcribed on our server, or by Groq if it is unavailable. Text goes to Cloudflare or Groq for summaries and answers. When off, new recordings and questions are not processed.', 'التسجيلات بتتكتب على السيرفر بتاعنا، أو عن طريق Groq لو مش شغال. والنص بيروح لـ Cloudflare أو Groq علشان الملخص والإجابات. لو مقفول، التسجيلات والأسئلة الجديدة مش هتتعالج.')),
        ),
        ListTile(contentPadding: EdgeInsets.zero, title: Text(context.t('Privacy policy', 'سياسة الخصوصية')), trailing: const Icon(Icons.open_in_new), onTap: () => openSite(context, 'privacy.html')),
        ListTile(contentPadding: EdgeInsets.zero, title: Text(context.t('Terms of use', 'شروط الاستخدام')), trailing: const Icon(Icons.open_in_new), onTap: () => openSite(context, 'terms.html')),
        _title(context.t('AI assistants', 'المساعدين')),
        Text(context.t('Connect Claude or another assistant so it can read your memories. In its connector settings, add this address and sign in:',
            'وصل Claude أو مساعد تاني علشان يقدر يقرا ذكرياتك. من إعدادات الـ connectors ضيف العنوان ده وسجل دخول:')),
        Card(child: ListTile(
          title: const SelectableText(mcpUrl, textDirection: TextDirection.ltr),
          trailing: IconButton(tooltip: context.t('Copy', 'نسخ'), icon: const Icon(Icons.copy), onPressed: () { Clipboard.setData(const ClipboardData(text: mcpUrl)); context.say(context.t('Copied', 'اتنسخ')); }),
        )),
        Text(context.t('Read-only. It covers all your workspaces.', 'قراءة بس. وبيشمل كل مساحات العمل.'), style: context.type.bodySmall),
        FutureBuilder(future: _assistants, builder: (context, s) => Column(children: [
          if (s.hasError) Text(context.t('Could not load connected assistants.', 'ماقدرناش نحمل المساعدين المتوصلين.')),
          for (final g in s.data ?? <OAuthGrant>[])
            ListTile(
              contentPadding: EdgeInsets.zero, leading: const Icon(Icons.smart_toy_outlined), title: Text(g.client.clientName ?? context.t('Unnamed app', 'تطبيق من غير اسم')),
              subtitle: Text(context.t('Connected ${context.day(g.grantedAt.toLocal())}', 'متوصل من ${context.day(g.grantedAt.toLocal())}')),
              trailing: TextButton(
                onPressed: _busy ? null : () => _try(() async { await app.repo.disconnect(g.client.clientId); if (mounted) setState(() { _assistants = app.repo.assistants(); }); }),
                child: Text(context.t('Disconnect', 'افصل'))),
            ),
        ])),
        _title(context.t('Account', 'الحساب')),
        Text(Supabase.instance.client.auth.currentUser?.email ?? '', textDirection: TextDirection.ltr),
        const SizedBox(height: 12),
        OutlinedButton(onPressed: _busy ? null : () async { if (await _okToLeave()) await _try(() => Supabase.instance.client.auth.signOut(scope: SignOutScope.local)); }, child: Text(context.t('Sign out', 'تسجيل الخروج'))),
        TextButton(style: TextButton.styleFrom(foregroundColor: context.colors.error), onPressed: _busy ? null : _deleteAccount, child: Text(context.t('Delete my account', 'امسح حسابي'))),
      ]);

  Widget _title(String t) => Padding(padding: const EdgeInsets.only(top: 24, bottom: 8), child: Text(t, style: context.type.titleMedium));
}
