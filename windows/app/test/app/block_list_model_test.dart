import 'package:flutter_test/flutter_test.dart';
import 'package:wayfork/app/model/app_model.dart';
import 'package:wayfork/core/model/settings.dart';

import 'fakes.dart';

void main() {
  Map<String, Object?> list({String? checkedAt}) => {
    'available': true,
    'version': '202612251240',
    'entries': 69721,
    'checkedAt': ?checkedAt,
  };

  Settings blocking({bool autoUpdate = true}) => Settings(
    blockList: BlockListSettings(isEnabled: true, autoUpdate: autoUpdate),
  );

  Future<Harness> started(
    Settings settings,
    Map<String, Object?> status,
  ) async {
    final harness = Harness(settings: settings)..service.blockList = status;
    addTearDown(harness.dispose);
    await harness.start();
    await Future<void>.delayed(const Duration(milliseconds: 50));
    return harness;
  }

  test('a list not checked for a day is updated after the start', () async {
    final harness = await started(
      blocking(),
      list(checkedAt: '2020-01-01T00:00:00Z'),
    );

    expect(harness.service.blockListUpdates, 1);
    expect(harness.model.blockList.entries, 69721);
  });

  test('a fresh check, or the daily switch off, leaves the list', () async {
    final fresh = await started(
      blocking(),
      list(checkedAt: DateTime.now().toUtc().toIso8601String()),
    );
    final off = await started(blocking(autoUpdate: false), list());

    expect(fresh.service.blockListUpdates, 0);
    expect(off.service.blockListUpdates, 0);
  });

  test('a failed update is shown and the list stays', () async {
    final harness = await started(blocking(autoUpdate: false), list());
    harness.service.blockListError = 'download failed';

    await harness.model.updateBlockList();

    expect(harness.model.blockListUpdateError, 'download failed');
    expect(harness.model.blockList.entries, 69721);
    expect(harness.model.isUpdatingBlockList, false);
  });

  test(
    'an own list is used, updated from its address, and left again',
    () async {
      final harness = await started(blocking(autoUpdate: false), list());
      final model = harness.model;

      expect(await model.useCustomBlockList('http://a.example/l'), isNotNull);
      expect(harness.fetchedLists, isEmpty);

      // The page of a file on GitHub becomes the file itself.
      expect(
        await model.useCustomBlockList(
          'https://github.com/o/r/blob/main/dir/list.txt',
        ),
        isNull,
      );
      const raw = 'https://raw.githubusercontent.com/o/r/main/dir/list.txt';
      expect(model.settings.blockList.customURL, raw);
      expect(model.blockList.source, raw);

      await model.updateBlockList();
      expect(harness.fetchedLists.map((url) => '$url'), [raw, raw]);

      await model.useStandardBlockList();
      expect(model.settings.blockList.customURL, isNull);
      expect(model.blockList.source, isNull);
    },
  );

  test('a refused own list leaves the settings alone', () async {
    final harness = await started(blocking(autoUpdate: false), list());
    harness.service.blockListError = 'no usable entries';

    final error = await harness.model.useCustomBlockList('https://a.example/l');

    expect(error, 'no usable entries');
    expect(harness.model.settings.blockList.customURL, isNull);
    expect(harness.model.blockListUpdateError, isNull);
  });

  test('a service on another list than the settings is put right', () async {
    final harness = await started(blocking(autoUpdate: false), {
      ...list(checkedAt: DateTime.now().toUtc().toIso8601String()),
      'source': 'https://old.example/l',
    });

    expect(harness.service.blockListUpdates, 1);
    expect(harness.model.blockList.source, isNull);
  });

  test('the store keeps the daily switch only when it is off', () {
    expect(const BlockListSettings().toJson(), isNot(contains('autoUpdate')));
    final off = const BlockListSettings(autoUpdate: false).toJson();
    expect(BlockListSettings.fromJson(off).autoUpdate, false);
  });
}
