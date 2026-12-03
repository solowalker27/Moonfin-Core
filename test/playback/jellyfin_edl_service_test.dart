import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:playback_jellyfin/playback_jellyfin.dart';
import 'package:server_core/server_core.dart';
import 'package:server_jellyfin/server_jellyfin.dart';

const _itemId = '00112233445566778899aabbccddeeff';
const _versionId = 'ffeeddcc-bbaa-9988-7766-554433221100';

void main() {
  late JellyfinMediaServerClient client;
  late JellyfinEdlService service;
  late List<({String method, Uri uri, String? authorization})> requests;
  late int status;
  late List<int> body;
  late ContentType contentType;
  late bool redirect;

  setUp(() async {
    requests = [];
    status = HttpStatus.ok;
    body = utf8.encode('0 1 mute\n2 3 cut');
    contentType = ContentType('text', 'plain', charset: 'utf-8');
    redirect = false;
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    server.listen((request) async {
      requests.add((
        method: request.method,
        uri: request.uri,
        authorization: request.headers.value(HttpHeaders.authorizationHeader),
      ));
      if (redirect && request.uri.path.startsWith('/jellyfin/')) {
        await request.response.redirect(
          Uri(path: '/canonical${request.uri.path}', query: request.uri.query),
          status: HttpStatus.temporaryRedirect,
        );
        return;
      }
      request.response
        ..statusCode = status
        ..headers.contentType = contentType
        ..add(body);
      await request.response.close();
    });
    client =
        JellyfinMediaServerClient(
            baseUrl: 'http://127.0.0.1:${server.port}/jellyfin',
            deviceInfo: const DeviceInfo(
              id: 'edl-device',
              name: 'Test device',
              appName: 'Moonfin',
              appVersion: '1.0',
            ),
          )
          ..accessToken = 'initial-token'
          ..userId = 'signed-in-user';
    addTearDown(client.dispose);
    service = JellyfinEdlService(client);
  });

  test(
    'uses the active token, base path, and selected media version',
    () async {
      client.accessToken = 'current-user-token';
      final policy = await service.load(_itemId, _versionId);

      expect(policy?.shouldMuteAt(Duration.zero), isTrue);
      expect(
        policy?.skipTargetAt(const Duration(seconds: 2)),
        const Duration(seconds: 3),
      );
      final request = requests.single;
      expect(request.method, 'GET');
      expect(request.uri.path, '/jellyfin/Plugins/Edl/ByItem/$_itemId');
      expect(request.uri.queryParameters, {'mediaSourceId': _versionId});
      expect(request.authorization, contains('Token="current-user-token"'));
    },
  );

  test('treats 404 as no export and omits an unspecified version', () async {
    status = HttpStatus.notFound;
    body = [];

    expect(await service.load(_itemId, null), isNull);
    expect(requests.single.uri.queryParameters, isEmpty);
  });

  test(
    'keeps the selected version and reads raw bytes after a redirect',
    () async {
      redirect = true;

      final policy = await service.load(_itemId, _versionId);

      expect(policy?.shouldMuteAt(Duration.zero), isTrue);
      expect(requests.map((request) => request.uri.path), [
        '/jellyfin/Plugins/Edl/ByItem/$_itemId',
        '/canonical/jellyfin/Plugins/Edl/ByItem/$_itemId',
      ]);
      expect(requests.last.uri.queryParameters, {'mediaSourceId': _versionId});
      expect(requests.last.authorization, contains('Token="initial-token"'));
    },
  );

  test('does not request the default export for a dynamic source', () async {
    expect(await service.load(_itemId, 'dynamic-stream'), isNull);
    expect(requests, isEmpty);
  });

  test('retains diagnostics from an invalid export response', () async {
    status = 422;
    contentType = ContentType.json;
    body = utf8.encode(
      jsonEncode({
        'Diagnostics': [
          {'LineNumber': 3, 'Message': 'Unsupported action'},
        ],
      }),
    );

    await expectLater(
      service.load(_itemId, _versionId),
      throwsA(
        isA<JellyfinEdlException>()
            .having((error) => error.statusCode, 'status', status)
            .having(
              (error) => error.toString(),
              'diagnostic message',
              allOf(contains('3'), contains('Unsupported action')),
            ),
      ),
    );
  });

  test('distinguishes server failure from an absent export', () async {
    status = HttpStatus.internalServerError;

    await expectLater(
      service.load(_itemId, null),
      throwsA(
        isA<JellyfinEdlException>().having(
          (error) => error.statusCode,
          'status',
          status,
        ),
      ),
    );
  });

  for (final (width, endian) in [
    (2, Endian.little),
    (2, Endian.big),
    (4, Endian.little),
    (4, Endian.big),
  ]) {
    final byteOrder = endian == Endian.big ? 'BE' : 'LE';
    test('decodes a UTF-${width * 8}$byteOrder BOM export', () async {
      const edl = '\uFEFF# 🎬\n0 1 mute';
      final units = width == 2 ? edl.codeUnits : edl.runes.toList();
      final bytes = ByteData(units.length * width);
      for (var i = 0; i < units.length; i++) {
        if (width == 2) {
          bytes.setUint16(i * width, units[i], endian);
        } else {
          bytes.setUint32(i * width, units[i], endian);
        }
      }
      body = bytes.buffer.asUint8List();

      final policy = await service.load(_itemId, _versionId);
      expect(policy?.shouldMuteAt(Duration.zero), isTrue);
      expect(policy?.shouldMuteAt(const Duration(seconds: 1)), isFalse);
    });
  }
}
