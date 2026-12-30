import 'package:material_ui/material_ui.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../app.dart';
import '../config.dart';

class SignInScreen extends StatefulWidget {
  const SignInScreen({super.key});
  @override
  State<SignInScreen> createState() => _SignInScreenState();
}

class _SignInScreenState extends State<SignInScreen> {
  final _form = GlobalKey<FormState>(), _email = TextEditingController(), _password = TextEditingController();
  bool _new = false, _busy = false, _hidden = true;

  @override
  void dispose() {
    _email.dispose();
    _password.dispose();
    super.dispose();
  }

  Future<void> _run(Future<void> Function(GoTrueClient) action) async {
    setState(() => _busy = true);
    try {
      await action(Supabase.instance.client.auth);
    } on AuthException catch (e) {
      if (!mounted) return;
      context.say(switch (e.code) {
        'invalid_credentials' => context.t('Email or password is not right.', 'الإيميل أو كلمة السر غلط.'),
        'user_already_exists' => context.t('This email already has an account. Sign in instead.', 'الإيميل ده له حساب. سجل دخول.'),
        'weak_password' => context.t('Choose a stronger password.', 'اختار كلمة سر أقوى.'),
        'email_not_confirmed' => context.t('Open the link we emailed you first.', 'افتح اللينك اللي بعتناه على الإيميل الأول.'),
        _ => context.t('Could not continue. Try again shortly.', 'مانفعش نكمل. جرب تاني بعد شوية.'),
      });
    } on Object {
      if (mounted) context.sayFailed();
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _submit() {
    if (!_form.currentState!.validate()) return;
    _run((auth) async {
      final email = _email.text.trim();
      if (!_new) {
        await auth.signInWithPassword(email: email, password: _password.text);
      } else {
        final r = await auth.signUp(email: email, password: _password.text);
        if (r.session == null && mounted) {
          context.say(context.t('Check your email to finish creating your account.', 'شوف إيميلك علشان تكمل إنشاء الحساب.'));
        }
      }
    });
  }

  void _forgot() {
    if (!_email.text.contains('@')) {
      return context.say(context.t('Type your email first.', 'اكتب إيميلك الأول.'));
    }
    _run((auth) async {
      await auth.resetPasswordForEmail(_email.text.trim(), redirectTo: '$siteUrl/reset/');
      if (mounted) context.say(context.t('If that account exists, a reset link is on its way.', 'لو الحساب موجود، هيوصلك لينك لتغيير كلمة السر.'));
    });
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        body: SafeArea(
          child: Center(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(24),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 420),
                child: Form(
                  key: _form,
                  child: AutofillGroup(
                    child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, spacing: 14, children: [
                      Text('MEMORA AI', style: context.type.labelLarge?.copyWith(color: context.colors.primary, letterSpacing: 2)),
                      Text(context.t('Remember every conversation', 'افتكر كل كلمة اتقالت'), style: context.type.headlineMedium),
                      Text(context.t('Record a talk, get the summary and tasks, then ask about it later. Arabic and English, even in one sentence.',
                          'سجل كلامك، وخد الملخص والمهام، واسأل عنه بعدين. عربي وإنجليزي، حتى في نفس الجملة.')),
                      const SizedBox(height: 6),
                      TextFormField(
                        controller: _email, keyboardType: TextInputType.emailAddress, autofillHints: const [AutofillHints.email],
                        textDirection: TextDirection.ltr, decoration: InputDecoration(labelText: context.t('Email', 'الإيميل')),
                        validator: (v) => v != null && v.contains('@') ? null : context.t('Enter your email', 'اكتب الإيميل'),
                      ),
                      TextFormField(
                        controller: _password, obscureText: _hidden, textDirection: TextDirection.ltr,
                        autofillHints: [_new ? AutofillHints.newPassword : AutofillHints.password],
                        onFieldSubmitted: (_) => _submit(),
                        decoration: InputDecoration(
                          labelText: context.t('Password', 'كلمة السر'),
                          suffixIcon: IconButton(
                            tooltip: context.t('Show or hide password', 'إظهار أو إخفاء كلمة السر'),
                            onPressed: () => setState(() => _hidden = !_hidden),
                            icon: Icon(_hidden ? Icons.visibility_outlined : Icons.visibility_off_outlined),
                          ),
                        ),
                        validator: (v) => (v ?? '').length >= (_new ? 8 : 1) ? null : context.t('Use at least 8 characters', '٨ حروف على الأقل'),
                      ),
                      FilledButton(
                          onPressed: _busy ? null : _submit,
                          child: Text(_new ? context.t('Create account', 'إنشاء حساب') : context.t('Sign in', 'تسجيل الدخول'))),
                      TextButton(
                          onPressed: _busy ? null : () => setState(() => _new = !_new),
                          child: Text(_new ? context.t('I already have an account', 'عندي حساب') : context.t('Create a new account', 'إنشاء حساب جديد'))),
                      if (!_new) TextButton(onPressed: _busy ? null : _forgot, child: Text(context.t('Forgot password?', 'نسيت كلمة السر؟'))),
                    ]),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
}

class ConsentScreen extends StatefulWidget {
  const ConsentScreen({super.key});
  @override
  State<ConsentScreen> createState() => _ConsentScreenState();
}

class _ConsentScreenState extends State<ConsentScreen> {
  bool _terms = false, _recording = false, _ai = false, _busy = false;

  Future<void> _continue() async {
    setState(() => _busy = true);
    try {
      await app.consent({'terms': true, 'privacy': true, 'recording': true, 'ai_processing': _ai});
    } on Object {
      if (mounted) context.sayFailed();
    }
    if (mounted) setState(() => _busy = false);
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(actions: [
          TextButton(onPressed: () => Supabase.instance.client.auth.signOut(scope: SignOutScope.local), child: Text(context.t('Sign out', 'خروج')))
        ]),
        body: ListView(padding: const EdgeInsets.fromLTRB(20, 0, 20, 32), children: [
          Text(context.t('Before you record', 'قبل ما تسجل'), style: context.type.headlineMedium),
          const SizedBox(height: 12),
          CheckboxListTile(
            contentPadding: EdgeInsets.zero, value: _terms, onChanged: (v) => setState(() => _terms = v!),
            title: Text(context.t('I agree to the terms and privacy policy', 'موافق على الشروط وسياسة الخصوصية')),
          ),
          Wrap(children: [
            TextButton(onPressed: () => openSite(context, 'terms.html'), child: Text(context.t('Read the terms', 'اقرا الشروط'))),
            TextButton(onPressed: () => openSite(context, 'privacy.html'), child: Text(context.t('Read the privacy policy', 'اقرا سياسة الخصوصية'))),
          ]),
          CheckboxListTile(
            contentPadding: EdgeInsets.zero, value: _recording, onChanged: (v) => setState(() => _recording = v!),
            title: Text(context.t('I will tell people before I record them', 'هقول للناس قبل ما أسجلهم')),
            subtitle: Text(context.t('You may also need their permission by law.', 'وممكن القانون يطلب موافقتهم كمان.')),
          ),
          CheckboxListTile(
            contentPadding: EdgeInsets.zero, value: _ai, onChanged: (v) => setState(() => _ai = v!),
            title: Text(context.t('Send my recordings to AI for transcripts, summaries and answers', 'ابعت تسجيلاتي للذكاء الاصطناعي علشان النص والملخص والإجابات')),
            subtitle: Text(context.t('Our own server writes the transcript. If it is unavailable, Groq in the United States does it. Text goes to Cloudflare, or Groq as a backup, for summaries and answers. Audio is deleted after transcription unless you choose to keep it. Optional, but recordings are not processed without it.',
                'السيرفر بتاعنا بيكتب النص. لو مش شغال، Groq في أمريكا بيكتبه. النص بيروح لـ Cloudflare، أو Groq كاحتياطي، علشان الملخص والإجابات. الصوت بيتمسح بعد كتابة النص إلا لو اخترت تحتفظ بيه. اختياري، بس من غيره التسجيلات مش هتتعالج.')),
          ),
          const SizedBox(height: 20),
          FilledButton(onPressed: _terms && _recording && !_busy ? _continue : null, child: Text(context.t('Continue', 'كمل'))),
        ]),
      );
}
