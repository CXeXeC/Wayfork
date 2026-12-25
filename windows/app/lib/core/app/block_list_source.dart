import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:wayfork/core/version.dart';

/// Why a list of the user's choice cannot be used; [message] is for the UI.
final class BlockListSourceException implements Exception {
  const BlockListSourceException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// The user's own block list (F18): an https address or a file on this PC. The
/// app loads it with the user's rights and hands the text to the privileged
/// service, which never opens a path a client chose, and an address only for
/// the daily update of a list that came in this way.
abstract final class BlockListSource {
  static const maxURLLength = 2048;
  static const maxBodyBytes = 32 << 20;
  static const maxRedirects = 5;
  static const timeout = Duration(seconds: 60);

  /// Checks and normalizes an address; throws [BlockListSourceException].
  static Uri parse(String input) {
    final text = input.trim();
    if (text.isEmpty) {
      throw const BlockListSourceException('Enter the address of a list');
    }
    final url = Uri.tryParse(text);
    if (url == null || text.length > maxURLLength || url.host.isEmpty) {
      throw const BlockListSourceException('Not a valid address');
    }
    if (!url.isScheme('https')) {
      throw const BlockListSourceException(
        'The address must start with https://',
      );
    }
    if (url.userInfo.isNotEmpty) {
      throw const BlockListSourceException(
        'The address must not contain a user name or password',
      );
    }
    return _rawFile(url.removeFragment());
  }

  /// GitHub's page for a file (`/owner/repo/blob/…`) is what people copy from
  /// the browser; the list itself is at the raw address.
  static Uri _rawFile(Uri url) {
    final path = url.pathSegments;
    if (url.host != 'github.com' || path.length < 5 || path[2] != 'blob') {
      return url;
    }
    return Uri(
      scheme: 'https',
      host: 'raw.githubusercontent.com',
      pathSegments: [path[0], path[1], ...path.skip(3)],
    );
  }

  /// Whether a stored source is an address; anything else is a file path.
  static bool isAddress(String source) => source.startsWith('https://');

  /// Loads a stored source, whichever kind it is.
  static Future<String> load(String source) =>
      isAddress(source) ? fetch(parse(source)) : readFile(source);

  static Future<String> readFile(String path) async {
    final file = File(path);
    try {
      if (await file.length().timeout(timeout) > maxBodyBytes) {
        throw const BlockListSourceException('the list is larger than 32 MB');
      }
      return decode(await file.readAsBytes().timeout(timeout));
    } on PathNotFoundException {
      throw const BlockListSourceException('the file was not found');
    } on TimeoutException {
      throw const BlockListSourceException('reading the file timed out');
    } on FileSystemException catch (error) {
      throw BlockListSourceException(
        'the file cannot be read: ${error.osError?.message ?? error.message}',
      );
    }
  }

  /// UTF-8, or UTF-16 when the text says so — Notepad can save either. Anything
  /// that is not text (an archive, a picture) is refused here: escaped for the
  /// pipe it could outgrow the message limit and cost the connection.
  static String decode(Uint8List bytes) {
    final text = _decode(bytes);
    if (text.contains('\u0000')) {
      throw const BlockListSourceException('this is not a text file');
    }
    return text;
  }

  static String _decode(Uint8List bytes) {
    if (bytes.length >= 2) {
      final endian = switch ((bytes[0], bytes[1])) {
        (0xFF, 0xFE) => Endian.little,
        (0xFE, 0xFF) => Endian.big,
        _ => null,
      };
      if (endian != null) {
        final data = ByteData.sublistView(bytes);
        return String.fromCharCodes([
          for (var at = 2; at + 1 < bytes.length; at += 2)
            data.getUint16(at, endian),
        ]);
      }
    }
    return utf8.decode(bytes, allowMalformed: true);
  }

  static Future<String> fetch(Uri url, {HttpClient? client}) async {
    final http = client ?? HttpClient();
    http.connectionTimeout = const Duration(seconds: 15);
    http.userAgent = 'Wayfork/${WayforkVersion.app}';
    try {
      return await _fetch(http, url).timeout(timeout);
    } on BlockListSourceException {
      rethrow;
    } on TimeoutException {
      throw const BlockListSourceException('download failed: timed out');
    } on SocketException catch (error) {
      throw BlockListSourceException('download failed: ${error.message}');
    } on Object catch (error) {
      throw BlockListSourceException('download failed: $error');
    } finally {
      if (client == null) http.close(force: true);
    }
  }

  static Future<String> _fetch(HttpClient http, Uri url, [int hop = 0]) async {
    final request = await http.getUrl(url);
    // Followed by hand: a redirect away from https is refused before that
    // address is contacted.
    request.followRedirects = false;
    request.headers.set(HttpHeaders.acceptHeader, 'text/plain, */*;q=0.1');
    final response = await request.close();
    if (response.isRedirect) {
      await response.listen(null).cancel();
      final location = response.headers.value(HttpHeaders.locationHeader);
      if (location == null || hop == maxRedirects) {
        throw const BlockListSourceException('the server redirects endlessly');
      }
      final next = url.resolve(location);
      if (!next.isScheme('https')) {
        throw const BlockListSourceException(
          'the server redirected away from https',
        );
      }
      return _fetch(http, next, hop + 1);
    }
    if (response.statusCode != HttpStatus.ok) {
      throw BlockListSourceException(
        'the server answered ${response.statusCode}',
      );
    }
    final bytes = BytesBuilder(copy: false);
    await for (final chunk in response) {
      bytes.add(chunk);
      if (bytes.length > maxBodyBytes) {
        throw const BlockListSourceException('the list is larger than 32 MB');
      }
    }
    return decode(bytes.takeBytes());
  }
}
