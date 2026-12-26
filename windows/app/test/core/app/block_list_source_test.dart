import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:wayfork/core/app/block_list_source.dart';

/// Sends every request to [server] without TLS and keeps what was asked for.
final class _Rerouted implements HttpClient {
  _Rerouted(this.server);

  final HttpServer server;
  final _client = HttpClient();
  final asked = <String>{};

  @override
  Future<HttpClientRequest> getUrl(Uri url) {
    asked.add(url.origin);
    return _client.getUrl(
      url.replace(
        scheme: 'http',
        host: server.address.address,
        port: server.port,
      ),
    );
  }

  @override
  void close({bool force = false}) => _client.close(force: force);

  @override
  Object? noSuchMethod(Invocation invocation) => null;
}

void main() {
  test('only plain https addresses pass', () {
    for (final bad in [
      '',
      'list.txt',
      'http://a.example/list.txt',
      'file:///C:/list.txt',
      'https://',
      'https://user:pw@a.example/list.txt',
    ]) {
      expect(
        () => BlockListSource.parse(bad),
        throwsA(isA<BlockListSourceException>()),
        reason: bad,
      );
    }
    expect(
      '${BlockListSource.parse(' https://a.example/l.txt?x=1#top ')}',
      'https://a.example/l.txt?x=1',
    );
  });

  test('the body comes back, a server error does not', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    server.listen((request) {
      if (request.uri.path == '/list') {
        request.response.write('ads.example\n');
      } else {
        request.response.statusCode = HttpStatus.notFound;
      }
      request.response.close();
    });
    Uri at(String path) => Uri.parse('http://127.0.0.1:${server.port}$path');

    expect(await BlockListSource.fetch(at('/list')), 'ads.example\n');
    await expectLater(
      BlockListSource.fetch(at('/missing')),
      throwsA(
        isA<BlockListSourceException>().having(
          (error) => error.message,
          'message',
          'the server answered 404',
        ),
      ),
    );
  });

  test('a redirect is followed on https only', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    server.listen((request) {
      final target = switch (request.uri.path) {
        '/moved' => '/list',
        '/away' => 'http://plain.example/list',
        '/loop' => '/loop',
        _ => null,
      };
      if (target == null) {
        request.response.write('ads.example\n');
      } else {
        request.response.statusCode = HttpStatus.found;
        request.response.headers.set(HttpHeaders.locationHeader, target);
      }
      request.response.close();
    });
    final client = _Rerouted(server);
    addTearDown(() => client.close(force: true));
    Future<String> fetch(String path) => BlockListSource.fetch(
      Uri.parse('https://a.example$path'),
      client: client,
    );
    Matcher refused(String message) => throwsA(
      isA<BlockListSourceException>().having(
        (error) => error.message,
        'message',
        message,
      ),
    );

    expect(await fetch('/moved'), 'ads.example\n');
    await expectLater(
      fetch('/away'),
      refused('the server redirected away from https'),
    );
    await expectLater(
      fetch('/loop'),
      refused('the server redirects endlessly'),
    );
    expect(client.asked, {'https://a.example'});
  });

  test('a file is read as UTF-8 or UTF-16, a missing one is named', () async {
    final directory = await Directory.systemTemp.createTemp('wayfork-list');
    addTearDown(() => directory.delete(recursive: true));
    final file = File('${directory.path}/hosts');

    await file.writeAsString('ads.example\n');
    expect(await BlockListSource.load(file.path), 'ads.example\n');

    const text = 'ads.example\r\n';
    await file.writeAsBytes([
      0xFF,
      0xFE,
      for (final unit in text.codeUnits) ...[unit & 0xFF, unit >> 8],
    ]);
    expect(await BlockListSource.load(file.path), text);

    // The first bytes of a ZIP archive.
    await file.writeAsBytes([0x50, 0x4B, 0x03, 0x04, 0x14, 0x00, 0x00, 0x00]);
    await expectLater(
      BlockListSource.load(file.path),
      throwsA(
        isA<BlockListSourceException>().having(
          (error) => error.message,
          'message',
          'this is not a text file',
        ),
      ),
    );

    await expectLater(
      BlockListSource.load('${directory.path}/gone.txt'),
      throwsA(
        isA<BlockListSourceException>().having(
          (error) => error.message,
          'message',
          'the file was not found',
        ),
      ),
    );
  });
}
