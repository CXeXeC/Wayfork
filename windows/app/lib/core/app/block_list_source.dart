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

/// The user's own block list (F18): its address and the download. The app
/// fetches it with the user's rights; the privileged service only gets the
/// text, so it never opens an address a client chose.
abstract final class BlockListSource {
  static const maxURLLength = 2048;
  static const maxBodyBytes = 16 << 20;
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

  static Future<String> _fetch(HttpClient http, Uri url) async {
    final request = await http.getUrl(url);
    request.headers.set(HttpHeaders.acceptHeader, 'text/plain, */*;q=0.1');
    final response = await request.close();
    if (response.redirects.any(
      (hop) => hop.location.hasScheme && !hop.location.isScheme('https'),
    )) {
      throw const BlockListSourceException(
        'the server redirected away from https',
      );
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
        throw const BlockListSourceException('the list is larger than 16 MB');
      }
    }
    return utf8.decode(bytes.takeBytes(), allowMalformed: true);
  }
}
