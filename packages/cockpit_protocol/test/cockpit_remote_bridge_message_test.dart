import 'dart:convert';

import 'package:cockpit_protocol/cockpit_remote_bridge_protocol.dart';
import 'package:test/test.dart';

void main() {
  group('CockpitRemoteBridgeRequest', () {
    test('round-trips JSON body and exposes uri', () {
      const request = CockpitRemoteBridgeRequest(
        requestId: 'req-1',
        method: 'POST',
        path: '/commands?wait=true',
        contentType: 'application/json',
        jsonBody: <String, Object?>{'command': 'tap', 'count': 1},
      );

      final decoded = CockpitRemoteBridgeRequest.fromJson(request.toJson());
      expect(decoded.requestId, 'req-1');
      expect(decoded.method, 'POST');
      expect(decoded.path, '/commands?wait=true');
      expect(decoded.uri.path, '/commands');
      expect(decoded.uri.queryParameters['wait'], 'true');
      expect(decoded.contentType, 'application/json');
      expect(decoded.jsonBody, <String, Object?>{'command': 'tap', 'count': 1});
      expect(decoded.bytesBase64, isNull);
      expect(decoded.binaryBody, isNull);
    });

    test('round-trips binary bytesBase64 payload', () {
      final bytes = <int>[0, 1, 2, 255];
      final request = CockpitRemoteBridgeRequest(
        requestId: 'req-bin',
        method: 'PUT',
        path: '/world/assets/deadbeef',
        contentType: 'application/octet-stream',
        bytesBase64: base64Encode(bytes),
      );

      final encoded = request.toJson();
      expect(encoded.containsKey('jsonBody'), isFalse);
      final decoded = CockpitRemoteBridgeRequest.fromJson(encoded);
      expect(decoded.binaryBody, bytes);
      expect(decoded.contentType, 'application/octet-stream');
      expect(decoded.jsonBody, isNull);
    });

    test('omits optional fields when absent', () {
      const request = CockpitRemoteBridgeRequest(
        requestId: 'req-empty',
        method: 'GET',
        path: '/health',
      );
      final json = request.toJson();
      expect(json.containsKey('contentType'), isFalse);
      expect(json.containsKey('jsonBody'), isFalse);
      expect(json.containsKey('bytesBase64'), isFalse);

      final decoded = CockpitRemoteBridgeRequest.fromJson(json);
      expect(decoded.contentType, isNull);
      expect(decoded.jsonBody, isNull);
      expect(decoded.bytesBase64, isNull);
    });

    test('rejects invalid fields, invalid base64, and mutual exclusion', () {
      final invalid = <Map<String, Object?>>[
        <String, Object?>{'requestId': '', 'method': 'GET', 'path': '/'},
        <String, Object?>{'requestId': 1, 'method': 'GET', 'path': '/'},
        <String, Object?>{'requestId': 'r', 'method': '', 'path': '/'},
        <String, Object?>{'requestId': 'r', 'method': 2, 'path': '/'},
        <String, Object?>{'requestId': 'r', 'method': 'GET', 'path': ''},
        <String, Object?>{'requestId': 'r', 'method': 'GET', 'path': false},
        <String, Object?>{
          'requestId': 'r',
          'method': 'GET',
          'path': '/',
          'contentType': 123,
        },
        <String, Object?>{
          'requestId': 'r',
          'method': 'POST',
          'path': '/',
          'jsonBody': <Object?>['not-an-object'],
        },
        <String, Object?>{
          'requestId': 'r',
          'method': 'POST',
          'path': '/',
          'jsonBody': <Object?, Object?>{1: 'non-string-key'},
        },
        <String, Object?>{
          'requestId': 'r',
          'method': 'PUT',
          'path': '/',
          'bytesBase64': 42,
        },
        <String, Object?>{
          'requestId': 'r',
          'method': 'POST',
          'path': '/',
          'jsonBody': <String, Object?>{'ok': true},
          'bytesBase64': base64Encode(<int>[1, 2, 3]),
        },
      ];
      for (final payload in invalid) {
        expect(
          () => CockpitRemoteBridgeRequest.fromJson(payload),
          throwsA(isA<FormatException>()),
          reason: '$payload',
        );
      }
      expect(
        () => CockpitRemoteBridgeRequest.fromJson(const <String, Object?>{
          'requestId': 'r',
          'method': 'PUT',
          'path': '/',
          'bytesBase64': '!!!not-base64!!!',
        }),
        throwsA(
          isA<FormatException>().having(
            (error) => error.message,
            'message',
            contains('"bytesBase64"'),
          ),
        ),
      );
    });
  });

  group('CockpitRemoteBridgeResponse', () {
    test('round-trips JSON and binary responses', () {
      const jsonResponse = CockpitRemoteBridgeResponse(
        requestId: 'resp-1',
        statusCode: 200,
        jsonBody: <String, Object?>{'ok': true},
      );
      final decodedJson = CockpitRemoteBridgeResponse.fromJson(
        jsonResponse.toJson(),
      );
      expect(decodedJson.requestId, 'resp-1');
      expect(decodedJson.statusCode, 200);
      expect(decodedJson.contentType, 'application/json');
      expect(decodedJson.jsonBody, <String, Object?>{'ok': true});
      expect(decodedJson.binaryBody, isNull);

      final bytes = <int>[9, 8, 7];
      final binaryResponse = CockpitRemoteBridgeResponse(
        requestId: 'resp-2',
        statusCode: 200,
        contentType: 'image/png',
        bytesBase64: base64Encode(bytes),
      );
      final decodedBinary = CockpitRemoteBridgeResponse.fromJson(
        binaryResponse.toJson(),
      );
      expect(decodedBinary.contentType, 'image/png');
      expect(decodedBinary.binaryBody, bytes);
      expect(decodedBinary.jsonBody, isNull);
    });

    test('fromEndpointResponse matches JSON and binary payloads', () {
      final jsonResponse = CockpitRemoteBridgeResponse.fromEndpointResponse(
        requestId: 'r-json',
        response: const CockpitRemoteSessionEndpointResponse.json(
          <String, Object?>{'status': 'ready'},
          statusCode: 201,
        ),
      );
      expect(jsonResponse.statusCode, 201);
      expect(jsonResponse.jsonBody, <String, Object?>{'status': 'ready'});
      expect(jsonResponse.bytesBase64, isNull);

      final binResponse = CockpitRemoteBridgeResponse.fromEndpointResponse(
        requestId: 'r-bin',
        response: const CockpitRemoteSessionEndpointResponse.binary(
          <int>[1, 2, 3],
          contentType: 'application/octet-stream',
          statusCode: 200,
        ),
      );
      expect(binResponse.contentType, 'application/octet-stream');
      expect(binResponse.binaryBody, <int>[1, 2, 3]);
      expect(binResponse.jsonBody, isNull);
    });

    test('defaults missing contentType and rejects invalid payloads', () {
      final minimal = CockpitRemoteBridgeResponse.fromJson(<String, Object?>{
        'requestId': 'r-min',
        'statusCode': 204,
      });
      expect(minimal.contentType, 'application/json');

      final invalid = <Map<String, Object?>>[
        <String, Object?>{'requestId': '', 'statusCode': 200},
        <String, Object?>{'requestId': null, 'statusCode': 200},
        <String, Object?>{'requestId': 'r', 'statusCode': '200'},
        <String, Object?>{'requestId': 'r', 'statusCode': 99},
        <String, Object?>{'requestId': 'r', 'statusCode': 600},
        <String, Object?>{
          'requestId': 'r',
          'statusCode': 200,
          'contentType': true,
        },
        <String, Object?>{
          'requestId': 'r',
          'statusCode': 200,
          'jsonBody': 'bad',
        },
        <String, Object?>{
          'requestId': 'r',
          'statusCode': 200,
          'jsonBody': <Object?, Object?>{7: 'bad-key'},
        },
        <String, Object?>{
          'requestId': 'r',
          'statusCode': 200,
          'bytesBase64': 123,
        },
        <String, Object?>{
          'requestId': 'r',
          'statusCode': 200,
          'jsonBody': <String, Object?>{'a': 1},
          'bytesBase64': base64Encode(<int>[1]),
        },
      ];
      for (final payload in invalid) {
        expect(
          () => CockpitRemoteBridgeResponse.fromJson(payload),
          throwsA(isA<FormatException>()),
          reason: '$payload',
        );
      }
      expect(
        () => CockpitRemoteBridgeResponse.fromJson(const <String, Object?>{
          'requestId': 'r',
          'statusCode': 200,
          'bytesBase64': '***invalid***',
        }),
        throwsA(
          isA<FormatException>().having(
            (error) => error.message,
            'message',
            contains('"bytesBase64"'),
          ),
        ),
      );
    });
  });
}
