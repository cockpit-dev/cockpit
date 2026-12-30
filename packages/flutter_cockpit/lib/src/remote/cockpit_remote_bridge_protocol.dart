import 'dart:async';
import 'dart:convert';

import 'package:cockpit_protocol/cockpit_remote_bridge_protocol.dart'
    show CockpitRemoteBridgeRequest, CockpitRemoteBridgeResponse;

import 'cockpit_remote_session_endpoint_handler.dart';

export 'package:cockpit_protocol/cockpit_remote_bridge_protocol.dart'
    show CockpitRemoteBridgeRequest, CockpitRemoteBridgeResponse;

typedef CockpitRemoteBridgeBinaryFileReader =
    FutureOr<List<int>> Function(String sourceFilePath);

typedef CockpitRemoteSessionEndpointRequestHandler =
    Future<CockpitRemoteSessionEndpointResponse> Function(
      CockpitRemoteSessionEndpointRequest request,
    );

final class CockpitRemoteSessionBridgeProtocol {
  const CockpitRemoteSessionBridgeProtocol({
    required CockpitRemoteSessionEndpointRequestHandler requestHandler,
    CockpitRemoteBridgeBinaryFileReader? binaryFileReader,
  }) : _requestHandler = requestHandler,
       _binaryFileReader = binaryFileReader;

  final CockpitRemoteSessionEndpointRequestHandler _requestHandler;
  final CockpitRemoteBridgeBinaryFileReader? _binaryFileReader;

  Future<String> handleRawMessage(String message) async {
    var requestId = 'unknown';
    try {
      final decoded = jsonDecode(message);
      if (decoded is! Map<Object?, Object?>) {
        return _encodeBridgeError(
          requestId: requestId,
          statusCode: 400,
          error: 'bridgeInvalidMessage',
          message: 'Bridge message payload must be a JSON object.',
        );
      }
      final requestJson = Map<String, Object?>.from(decoded);
      final rawRequestId = requestJson['requestId'];
      if (rawRequestId is String && rawRequestId.isNotEmpty) {
        requestId = rawRequestId;
      }

      final request = CockpitRemoteBridgeRequest.fromJson(requestJson);
      requestId = request.requestId;
      final endpointResponse = await _requestHandler(
        CockpitRemoteSessionEndpointRequest(
          method: request.method,
          uri: request.uri,
          jsonBody: request.jsonBody ?? const <String, Object?>{},
          binaryBody: request.binaryBody,
          contentType: request.contentType,
        ),
      );
      return jsonEncode(
        (await _bridgeResponseFromEndpointResponse(
          requestId: requestId,
          response: endpointResponse,
        )).toJson(),
      );
    } on FormatException catch (error) {
      return _encodeBridgeError(
        requestId: requestId,
        statusCode: 400,
        error: 'bridgeInvalidMessage',
        message: error.message,
      );
    } on Object catch (error) {
      return _encodeBridgeError(
        requestId: requestId,
        statusCode: 500,
        error: 'bridgeRequestFailed',
        message: '$error',
      );
    }
  }

  Future<CockpitRemoteBridgeResponse> _bridgeResponseFromEndpointResponse({
    required String requestId,
    required CockpitRemoteSessionEndpointResponse response,
  }) async {
    final sourceFilePath = response.sourceFilePath;
    if (sourceFilePath == null) {
      return CockpitRemoteBridgeResponse(
        requestId: requestId,
        statusCode: response.statusCode,
        contentType: response.contentType,
        jsonBody: response.jsonBody,
        bytesBase64: response.binaryBody == null
            ? null
            : base64Encode(response.binaryBody!),
      );
    }

    final reader = _binaryFileReader;
    if (reader == null) {
      return CockpitRemoteBridgeResponse(
        requestId: requestId,
        statusCode: 500,
        jsonBody: const <String, Object?>{
          'error': 'bridgeBinaryFileUnsupported',
          'message':
              'The bridge cannot serialize a file-backed endpoint response without a binary file reader.',
        },
      );
    }

    late final List<int> bytes;
    try {
      bytes = await Future<List<int>>.value(reader(sourceFilePath));
    } on Object catch (error) {
      return CockpitRemoteBridgeResponse(
        requestId: requestId,
        statusCode: 500,
        jsonBody: <String, Object?>{
          'error': 'bridgeBinaryFileReadFailed',
          'message':
              'The bridge could not read a file-backed response: '
              '$error',
        },
      );
    }
    if (bytes.isEmpty) {
      return CockpitRemoteBridgeResponse(
        requestId: requestId,
        statusCode: 500,
        jsonBody: <String, Object?>{
          'error': 'bridgeBinaryFileEmpty',
          'message':
              'The bridge read an empty file-backed response: $sourceFilePath',
        },
      );
    }
    return CockpitRemoteBridgeResponse(
      requestId: requestId,
      statusCode: response.statusCode,
      contentType: response.contentType,
      bytesBase64: base64Encode(bytes),
    );
  }

  String _encodeBridgeError({
    required String requestId,
    required int statusCode,
    required String error,
    required String message,
  }) {
    return jsonEncode(
      CockpitRemoteBridgeResponse(
        requestId: requestId,
        statusCode: statusCode,
        jsonBody: <String, Object?>{'error': error, 'message': message},
      ).toJson(),
    );
  }
}
