import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:wayfork/core/app/block_list_source.dart';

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
