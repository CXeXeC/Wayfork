part of 'general_page.dart';

/// Where the block list comes from (F18).
enum _ListKind {
  standard,
  address,
  file;

  /// The kind of a stored `customSource`.
  static _ListKind of(String? source) => switch (source) {
    null => standard,
    final source when BlockListSource.isAddress(source) => address,
    _ => file,
  };
}

/// The rows of General › Blocking about the list itself: the daily update, where
/// the list comes from, and *Update now* (F18).
class _BlockListRows extends StatefulWidget {
  const _BlockListRows({required this.model, required this.picker});

  final AppModel model;
  final FilePicker picker;

  @override
  State<_BlockListRows> createState() => _BlockListRowsState();
}

class _BlockListRowsState extends State<_BlockListRows> {
  late final _listURL = TextEditingController(
    text: _storedKind == _ListKind.address ? _storedSource : '',
  );
  String? _listError;

  /// Which kind the box shows. Kept here: picking an own list has to open its
  /// row before there is a source to store.
  late var _listKind = _storedKind;

  String? get _storedSource => widget.model.settings.blockList.customSource;
  _ListKind get _storedKind => _ListKind.of(_storedSource);

  /// The stored source this state was last lined up with.
  String? _seenSource;

  /// The service updates the list on its own; this only shows it.
  Timer? _refresh;

  @override
  void initState() {
    super.initState();
    _seenSource = _storedSource;
    unawaited(widget.model.refreshBlockList());
    _refresh = Timer.periodic(const Duration(minutes: 1), (_) {
      unawaited(widget.model.refreshBlockList());
    });
  }

  /// An import can bring another source while the page is open.
  @override
  void didUpdateWidget(_BlockListRows oldWidget) {
    super.didUpdateWidget(oldWidget);
    final source = _storedSource;
    if (source == _seenSource) return;
    _seenSource = source;
    _listKind = _storedKind;
    _listURL.text = _listKind == _ListKind.address ? source! : '';
    _listError = null;
  }

  void _chooseKind(_ListKind kind) {
    setState(() {
      _listKind = kind;
      _listError = null;
    });
    if (kind == _ListKind.standard) {
      unawaited(widget.model.useStandardBlockList());
    }
  }

  Future<void> _useAddress() async {
    await _use(() => widget.model.useBlockListAddress(_listURL.text));
    if (mounted && _listError == null) _listURL.text = _storedSource ?? '';
  }

  Future<void> _chooseFile() async {
    // Any file: hosts files have no extension.
    final path = await widget.picker.openFile(
      label: 'All files',
      extensions: const [],
      confirmButtonText: 'Use this list',
    );
    if (path == null || !mounted) return;
    await _use(() => widget.model.useBlockListFile(path));
  }

  Future<void> _use(Future<String?> Function() install) async {
    setState(() => _listError = null);
    final message = await install();
    if (mounted) setState(() => _listError = message);
  }

  @override
  void dispose() {
    _refresh?.cancel();
    _listURL.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final model = widget.model;
    final theme = FluentTheme.of(context);
    final info = model.blockList;
    final settings = model.settings;
    final rows = [
      _SettingRow(
        label: 'Update the list daily',
        hint: BlockListUpdateText.daily(isFile: model.blockListIsFile),
        child: ToggleSwitch(
          checked: settings.blockList.autoUpdate && !model.blockListIsFile,
          onChanged: info.isAvailable && !model.blockListIsFile
              ? (on) => unawaited(model.setBlockListAutoUpdate(enabled: on))
              : null,
        ),
      ),
      _SettingRow(
        label: 'List to use',
        hint: BlockListUpdateText.source,
        child: ComboBox<_ListKind>(
          value: _listKind,
          items: const [
            ComboBoxItem(
              value: _ListKind.standard,
              child: Text('Standard (oisd small)'),
            ),
            ComboBoxItem(
              value: _ListKind.address,
              child: Text('Your own, from the web'),
            ),
            ComboBoxItem(
              value: _ListKind.file,
              child: Text('Your own, from a file'),
            ),
          ],
          onChanged: info.isAvailable && !model.isUpdatingBlockList
              ? (kind) => _chooseKind(kind ?? _ListKind.standard)
              : null,
        ),
      ),
      if (_listKind != _ListKind.standard)
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: _listKind == _ListKind.address
                        ? TextBox(
                            key: const ValueKey('block-list-address'),
                            controller: _listURL,
                            placeholder: 'https://… address of the list',
                            onSubmitted: (_) => unawaited(_useAddress()),
                          )
                        : MonoText(
                            _storedKind == _ListKind.file
                                ? _storedSource!
                                : 'No file chosen',
                          ),
                  ),
                  const SizedBox(width: 6),
                  Button(
                    onPressed: !model.canUpdateBlockList
                        ? null
                        : _listKind == _ListKind.address
                        ? () => unawaited(_useAddress())
                        : () => unawaited(_chooseFile()),
                    child: Text(
                      _listKind == _ListKind.address
                          ? 'Use this list'
                          : 'Choose file…',
                    ),
                  ),
                ],
              ),
              if (_listError case final error?)
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: SecondaryText(
                    error,
                    color: theme.resources.systemFillColorCritical,
                  ),
                )
              else if (_storedKind != _listKind)
                const Padding(
                  padding: EdgeInsets.only(top: 4),
                  child: SecondaryText(
                    'The current list stays in use until yours is loaded',
                  ),
                ),
            ],
          ),
        ),
      _SettingRow(
        label: 'List updates',
        hint: BlockListUpdateText.status(
          info: info,
          isUpdating: model.isUpdatingBlockList,
          error: model.blockListUpdateError,
          isFile: model.blockListIsFile,
        ),
        child: Button(
          onPressed: info.isAvailable && model.canUpdateBlockList
              ? () => unawaited(model.updateBlockList())
              : null,
          child: Text(model.blockListIsFile ? 'Read file again' : 'Update now'),
        ),
      ),
    ];
    // One child of the section's card, so it draws the dividers in between.
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final (index, row) in rows.indexed) ...[
          if (index > 0)
            Divider(style: DividerThemeData(horizontalMargin: EdgeInsets.zero)),
          row,
        ],
      ],
    );
  }
}
