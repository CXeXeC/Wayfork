part of 'app_model.dart';

// Block list updates and the user's own list (F18, docs/design/08-windows.md,
// "Block list updates" and "Own block list"): the service keeps the list up to
// date on its own; the app tells it whether to, and loads an own list the first
// time with the user's rights.

extension AppModelBlockList on AppModel {
  /// The list in use as the service reported it, else what this build ships.
  BlockListInfo get blockList => _serviceBlockList ?? _installedBlockList;

  // Hourly, so the page follows what the service did on its own.
  void _scheduleBlockListSync() {
    _blockListTimer?.cancel();
    _blockListTimer = Timer.periodic(const Duration(hours: 1), (_) {
      unawaited(syncBlockList());
    });
  }

  Future<void> setBlockListAutoUpdate({required bool enabled}) async {
    await updateSettings(
      (settings) => settings.copyWith(
        blockList: settings.blockList.copyWith(autoUpdate: enabled),
      ),
    );
    unawaited(syncBlockList());
  }

  /// The settings name a file on this PC, which has no daily update.
  bool get blockListIsFile => switch (settings.blockList.customSource) {
    null => false,
    final source => !BlockListSource.isAddress(source),
  };

  bool get isUpdatingBlockList => _updatingBlockList;

  /// Why the last update attempt failed; null after a successful one.
  String? get blockListUpdateError => _blockListError;

  bool get canUpdateBlockList => _client.isConnected && !_updatingBlockList;

  /// Asks the service which list it uses. A failed request keeps what was known;
  /// an answer that there is none does not, or a plan would name a missing file.
  Future<void> refreshBlockList() async {
    if (!_client.isConnected) return;
    try {
      final info = await _client.getBlockList();
      _serviceBlockList = info.isAvailable ? info : null;
      _changed();
    } on Object catch (error) {
      logs.app(
        LogLevel.debug,
        'block list status: ${AppModel._describe(error)}',
      );
    }
  }

  /// Lines the service up with the settings: whether it updates the list daily
  /// — it does so on its own from then on, with the window or the app closed
  /// too — and which list it uses, which an import can change.
  Future<void> syncBlockList() async {
    await refreshBlockList();
    if (!_client.isConnected || _shuttingDown) return;
    final daily = settings.blockList.isEnabled && settings.blockList.autoUpdate;
    try {
      // Answers after an update when one was due.
      final result = await _client.setBlockListDaily(enabled: daily);
      // An update the user started meanwhile brings a newer answer.
      if (!_updatingBlockList) {
        _serviceBlockList = result.info.isAvailable ? result.info : null;
        _blockListError = result.error;
        _changed();
      }
    } on Object catch (error) {
      logs.app(
        LogLevel.debug,
        'daily block list update: ${AppModel._describe(error)}',
      );
    }
    final wanted = settings.blockList;
    final current = _serviceBlockList;
    if (wanted.isEnabled &&
        current != null &&
        current.source != wanted.customSource &&
        !_shuttingDown) {
      await updateBlockList();
    }
  }

  /// *Update now*. The list is downloaded, checked and swapped; on any failure
  /// the current one stays.
  Future<void> updateBlockList() =>
      _installBlockList(settings.blockList.customSource);

  /// Switches to the list at the address [input] once it was downloaded and
  /// accepted. Returns an error message, or null when it is in use.
  Future<String?> useBlockListAddress(String input) async {
    final String url;
    try {
      url = BlockListSource.parse(input).toString();
    } on BlockListSourceException catch (error) {
      return error.message;
    }
    return _useOwnBlockList(url);
  }

  /// The same for a file on this PC.
  Future<String?> useBlockListFile(String path) => _useOwnBlockList(path);

  Future<String?> _useOwnBlockList(String source) async {
    if (!canUpdateBlockList) {
      return _updatingBlockList
          ? 'An update is running, try again in a moment'
          : 'The Wayfork service is not connected';
    }
    await _installBlockList(source);
    if (_blockListError case final error?) {
      // The field shows it; the list in use has no problem.
      _blockListError = null;
      _changed();
      return error;
    }
    await updateSettings(
      (settings) => settings.copyWith(
        blockList: settings.blockList.copyWith(customSource: source),
      ),
    );
    return null;
  }

  /// Back to the list Wayfork ships and updates.
  Future<void> useStandardBlockList() async {
    if (settings.blockList.customSource == null) return;
    await updateSettings(
      (settings) => settings.copyWith(
        blockList: settings.blockList.copyWith(clearCustomSource: true),
      ),
    );
    await updateBlockList();
  }

  Future<void> _installBlockList(String? customSource) async {
    if (!canUpdateBlockList) return;
    _updatingBlockList = true;
    _blockListError = null;
    _changed();
    try {
      final result = customSource == null
          ? await _client.updateBlockList()
          : await _client.setCustomBlockList(
              source: customSource,
              text: await _loadBlockList(customSource),
            );
      _serviceBlockList = result.info.isAvailable ? result.info : null;
      _blockListError = result.error;
      if (result.error case final error?) {
        logs.app(LogLevel.warning, 'block list update failed: $error');
      } else {
        logs.app(
          LogLevel.info,
          result.changed ? 'block list updated' : 'block list is up to date',
        );
      }
    } on Object catch (error) {
      _blockListError = AppModel._describe(error);
      logs.app(LogLevel.warning, 'block list update: $_blockListError');
    } finally {
      _updatingBlockList = false;
      _changed();
    }
  }
}
