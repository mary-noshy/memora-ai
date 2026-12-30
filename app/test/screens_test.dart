import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:memora/app.dart';
import 'package:memora/data/models.dart';
import 'package:memora/ui/record.dart';
import 'package:memora/ui/session.dart';
import 'package:memora/ui/welcome.dart';

Widget host(Widget child, String lang, {double scale = 1}) => MaterialApp(
      locale: Locale(lang), supportedLocales: const [Locale('en'), Locale('ar')],
      localizationsDelegates: GlobalMaterialLocalizations.delegates, theme: theme(Brightness.light),
      home: Builder(builder: (c) => MediaQuery(data: MediaQuery.of(c).copyWith(textScaler: TextScaler.linear(scale)), child: child)),
    );

void main() {
  void phone(WidgetTester t) {
    t.view.physicalSize = const Size(360, 640);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
  }

  for (final lang in ['en', 'ar']) {
    testWidgets('$lang: recording cannot start until participants are informed', (t) async {
      phone(t);
      await t.pumpWidget(host(const Scaffold(body: SetupSheet(workspaceName: 'Business', upload: false)), lang));
      FilledButton button() => t.widget<FilledButton>(find.byWidgetPredicate((w) => w is FilledButton));
      expect(button().onPressed, isNull);
      await t.ensureVisible(find.byType(CheckboxListTile));
      await t.tap(find.byType(CheckboxListTile));
      await t.pump();
      expect(button().onPressed, isNotNull);
    });

    testWidgets('$lang: consent needs terms and recording duty, and AI is optional', (t) async {
      phone(t);
      await t.pumpWidget(host(const ConsentScreen(), lang));
      final boxes = find.byType(CheckboxListTile);
      expect(t.widgetList<CheckboxListTile>(boxes).every((b) => b.value == false), isTrue, reason: 'nothing pre-ticked');
      await t.tap(boxes.at(0));
      await t.tap(boxes.at(1));
      await t.pump();
      await t.scrollUntilVisible(find.byType(FilledButton), 100, scrollable: find.byType(Scrollable).first);
      expect(t.widget<FilledButton>(find.byType(FilledButton)).onPressed, isNotNull);
    });

    testWidgets('$lang: sign-in fits a small phone with large text', (t) async {
      phone(t);
      await t.pumpWidget(host(const SignInScreen(), lang, scale: 1.6));
      expect(t.takeException(), isNull);
      expect(Directionality.of(t.element(find.byType(Form))), lang == 'ar' ? TextDirection.rtl : TextDirection.ltr);
    });
  }

  testWidgets('a cited line deep in a long transcript is on screen straight away', (t) async {
    phone(t);
    final lines = [for (var i = 0; i < 2000; i++) Segment({'idx': i, 'start_seconds': i, 'text': 'line $i'})];
    await t.pumpWidget(host(Scaffold(body: Transcript(lines: lines, marked: 1500)), 'en'));
    expect(find.text('line 1500').hitTestable(), findsOneWidget);
  });

  testWidgets('a speaker is named once per turn, and tapping offers to rename', (t) async {
    phone(t);
    final tapped = <int>[];
    final lines = [for (final (i, who) in [1, 1, 2, null].indexed) Segment({'idx': i, 'start_seconds': i, 'text': 'line $i', 'speaker': who})];
    await t.pumpWidget(host(Scaffold(body: Transcript(lines: lines, names: const {'1': 'Sara'}, onSpeaker: tapped.add)), 'en'));
    expect(find.text('Sara'), findsOneWidget);
    await t.tap(find.text('Speaker 2'));
    expect(tapped, [2]);
  });

  test('mixed text reads in the right direction', () {
    expect(directionOf('هنبعت الـ proposal بكرة'), TextDirection.rtl);
    expect(directionOf('Send the proposal'), TextDirection.ltr);
  });
}
