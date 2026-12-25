import 'package:wayfork/core/app/feature_text.dart';

/// Strings of the list rows in the *Blocking* section (F18;
/// docs/design/08-windows.md, "Block list updates").
abstract final class BlockListUpdateText {
  /// The line beside *Update now*: what happened last, or what is going on.
  static String status({
    required BlockListInfo info,
    required bool isUpdating,
    required String? error,
    bool isFile = false,
  }) {
    if (isUpdating) return 'Loading the list…';
    if (error != null) return 'Update failed, the current list stays — $error';
    final checkedAt = info.checkedAt;
    if (checkedAt == null) return 'Not checked for a newer list yet';
    final checked =
        '${isFile ? 'File last read' : 'Last checked'} ${BlockListText.dateTime(checkedAt)}';
    return info.skipped == 0
        ? checked
        : '$checked · ${BlockListText.grouped(info.skipped)} lines not usable';
  }

  static String daily({required bool isFile}) => isFile
      ? 'Not for a file — it is read again only when you ask'
      : 'While blocking is on and Wayfork is running';

  static const source =
      'Your own can be a domain list, a hosts file or an AdBlock list';
}
