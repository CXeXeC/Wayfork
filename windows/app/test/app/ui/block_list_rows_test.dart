import 'package:fluent_ui/fluent_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wayfork/app/model/app_model.dart';

import 'general_page_test.dart' show controlFor, page;
import 'ui_harness.dart';

/// Picks an entry of the *List to use* box.
Future<void> chooseList(WidgetTester tester, String entry) async {
  final box = find.descendant(
    of: find
        .ancestor(of: find.text('List to use'), matching: find.byType(Row))
        .first,
    matching: find.byWidgetPredicate((widget) => widget is ComboBox),
  );
  await tester.ensureVisible(box);
  await tester.tap(box);
  await tester.pumpAndSettle();
  await tester.tap(find.text(entry).last);
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('an own block list is entered, refused and accepted', (
    tester,
  ) async {
    final app = await boot(tester);
    app.service.blockList = {'available': true, 'entries': 3, 'skipped': 2};
    await tester.runAsync(app.model.refreshBlockList);
    await tester.pumpWidget(page(app).widget);
    await tester.pumpAndSettle();

    final address = find.byKey(const ValueKey('block-list-address'));
    expect(address, findsNothing);
    await chooseList(tester, 'Your own, from the web');

    await tester.enterText(address, 'http://a.example/list.txt');
    await tester.ensureVisible(find.text('Use this list'));
    await tester.tap(find.text('Use this list'));
    await tester.pumpAndSettle();
    expect(find.text('The address must start with https://'), findsOneWidget);

    await tester.enterText(address, 'https://a.example/list.txt');
    await tester.tap(find.text('Use this list'));
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    await tester.pumpAndSettle();
    expect(
      app.model.settings.blockList.customSource,
      'https://a.example/list.txt',
    );
    expect(app.model.blockList.source, 'https://a.example/list.txt');
  });

  testWidgets('a block list file is picked and shown', (tester) async {
    final app = await boot(tester);
    app.service.blockList = {'available': true, 'entries': 3};
    await tester.runAsync(app.model.refreshBlockList);
    final shown = page(app);
    await tester.pumpWidget(shown.widget);
    await tester.pumpAndSettle();
    await chooseList(tester, 'Your own, from a file');
    expect(find.text('No file chosen'), findsOneWidget);

    // A cancelled dialog changes nothing.
    await tester.ensureVisible(find.text('Choose file…'));
    await tester.tap(find.text('Choose file…'));
    await tester.pumpAndSettle();
    expect(app.model.settings.blockList.customSource, isNull);

    const path = r'C:\Lists\hosts';
    shown.picker.file = path;
    await tester.tap(find.text('Choose file…'));
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    await tester.pumpAndSettle();
    expect(app.model.settings.blockList.customSource, path);
    expect(find.text(path), findsOneWidget);

    // Read again by hand only: the daily switch is off and out of reach.
    expect(find.text('Read file again'), findsOneWidget);
    final daily = tester.widget<ToggleSwitch>(
      controlFor<ToggleSwitch>('Update the list daily'),
    );
    expect(daily.checked, isFalse);
    expect(daily.onChanged, isNull);
  });

  testWidgets('an imported source shows while the page is open', (
    tester,
  ) async {
    final app = await boot(tester);
    app.service.blockList = {'available': true, 'entries': 3};
    await tester.runAsync(app.model.refreshBlockList);
    await tester.pumpWidget(page(app).widget);
    await tester.pumpAndSettle();
    final address = find.byKey(const ValueKey('block-list-address'));
    expect(address, findsNothing);

    const imported = 'https://b.example/list.txt';
    await tester.runAsync(
      () => app.model.updateSettings(
        (settings) => settings.copyWith(
          blockList: settings.blockList.copyWith(customSource: imported),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.widget<TextBox>(address).controller?.text, imported);
  });

  testWidgets('the page follows what the service updated on its own', (
    tester,
  ) async {
    final app = await boot(tester);
    app.service.blockList = {'available': true, 'entries': 3};
    await tester.pumpWidget(page(app).widget);
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    await tester.pumpAndSettle();
    expect(find.text('Not checked for a newer list yet'), findsOneWidget);

    app.service.blockList = {
      ...app.service.blockList,
      'checkedAt': '2026-12-25T12:00:00Z',
    };
    await tester.pump(const Duration(minutes: 1));
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('Last checked 2026-12-25'), findsOneWidget);
  });
}
