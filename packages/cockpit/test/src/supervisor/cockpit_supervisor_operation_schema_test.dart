import 'dart:convert';

import 'package:cockpit/src/supervisor/cockpit_supervisor_operation_catalog.dart';
import 'package:cockpit/src/supervisor/cockpit_supervisor_operation_schema.dart';
import 'package:cockpit/src/supervisor/cockpit_supervisor_runtime.dart';
import 'package:cockpit/src/system_control/cockpit_system_control_profile.dart';
import 'package:cockpit_protocol/cockpit_protocol.dart';
import 'package:json_schema/json_schema.dart';
import 'package:test/test.dart';

void main() {
  test('every advertised HTTP resource is documented in OpenAPI', () {
    final openApi = jsonDecode(cockpitV2OpenApiJson) as Map<String, Object?>;
    final paths = openApi['paths']! as Map<String, Object?>;

    for (final resource in cockpitSupervisorResourceDescriptors) {
      expect(paths, contains(resource.uriTemplate), reason: resource.kind);
      final path = paths[resource.uriTemplate]! as Map<String, Object?>;
      final operations = path.entries.where(
        (entry) => const <String>{'get', 'post', 'delete'}.contains(entry.key),
      );
      final exposesMediaType = operations.any((entry) {
        final operation = entry.value! as Map<String, Object?>;
        final responses = operation['responses']! as Map<String, Object?>;
        return responses.values.whereType<Map<String, Object?>>().any((value) {
          final content = value['content'];
          return content is Map<String, Object?> &&
              content.containsKey(resource.mediaType);
        });
      });
      expect(exposesMediaType, isTrue, reason: resource.kind);
    }
  });

  test('every operation exposes concise discovery help', () {
    for (final descriptor in CockpitSupervisorOperationCatalog.allOperations) {
      expect(descriptor.title, isNot(descriptor.kind), reason: descriptor.kind);
      expect(descriptor.title.length, lessThanOrEqualTo(64));
      expect(descriptor.description, isNotEmpty, reason: descriptor.kind);
      expect(
        descriptor.description,
        isNot('Cockpit ${descriptor.kind} operation.'),
        reason: descriptor.kind,
      );
    }
  });

  test('every advertised operation schema reference resolves', () {
    final document = CockpitSupervisorOperationSchema.document();
    final definitions = Map<String, Object?>.from(
      document[r'$defs']! as Map<Object?, Object?>,
    );

    for (final descriptor in CockpitSupervisorOperationCatalog.allOperations) {
      final request = Map<String, Object?>.from(
        definitions['${descriptor.kind}.request']! as Map<Object?, Object?>,
      );
      final response = Map<String, Object?>.from(
        definitions['${descriptor.kind}.response']! as Map<Object?, Object?>,
      );
      expect(
        definitions,
        contains('${descriptor.kind}.request'),
        reason: descriptor.requestSchemaRef,
      );
      expect(
        definitions,
        contains('${descriptor.kind}.response'),
        reason: descriptor.responseSchemaRef,
      );
      expect(request['x-cockpit-precision'], isNot('generic'));
      expect(response['x-cockpit-precision'], isNot('generic'));
      expect(() => JsonSchema.create(request), returnsNormally);
      expect(() => JsonSchema.create(response), returnsNormally);
      for (final example
          in (request['examples'] as List<Object?>?) ?? const <Object?>[]) {
        expect(
          JsonSchema.create(request).validate(example).isValid,
          isTrue,
          reason: '${descriptor.kind} request example: $example',
        );
      }
    }
  });

  test('lease listing schema keeps every response page bounded', () {
    final definitions = Map<String, Object?>.from(
      CockpitSupervisorOperationSchema.document()[r'$defs']!
          as Map<Object?, Object?>,
    );
    final request = Map<String, Object?>.from(
      definitions['lease.list.request']! as Map<Object?, Object?>,
    );
    final response = Map<String, Object?>.from(
      definitions['lease.list.response']! as Map<Object?, Object?>,
    );
    final properties = Map<String, Object?>.from(
      request['properties']! as Map<Object?, Object?>,
    );
    final state = Map<String, Object?>.from(
      properties['state']! as Map<Object?, Object?>,
    );
    final limit = Map<String, Object?>.from(
      properties['limit']! as Map<Object?, Object?>,
    );

    expect(
      (state['enum']! as List<Object?>).cast<String>(),
      CockpitLeaseState.values.map((value) => value.name),
    );
    expect(limit['default'], 50);
    expect(limit['maximum'], 200);
    expect(
      JsonSchema.create(request).validate(<String, Object?>{}).isValid,
      isTrue,
    );
    expect(
      JsonSchema.create(request).validate(<String, Object?>{
        'state': 'queued',
        'limit': 200,
        'before': 'lease-1',
      }).isValid,
      isTrue,
    );
    expect(
      JsonSchema.create(
        request,
      ).validate(<String, Object?>{'limit': 201}).isValid,
      isFalse,
    );
    expect(
      JsonSchema.create(response).validate(<String, Object?>{
        'items': <Object?>[
          for (var index = 0; index < 200; index += 1) <String, Object?>{},
        ],
        'total': 3113,
        'next': 'lease-200',
      }).isValid,
      isTrue,
    );
    expect(
      JsonSchema.create(response).validate(<String, Object?>{
        'items': <Object?>[
          for (var index = 0; index < 201; index += 1) <String, Object?>{},
        ],
        'total': 3113,
      }).isValid,
      isFalse,
    );
  });

  test('snapshot options schema matches the public protocol model', () {
    final definitions = Map<String, Object?>.from(
      CockpitSupervisorOperationSchema.document()[r'$defs']!
          as Map<Object?, Object?>,
    );
    final schema = JsonSchema.create(
      Map<String, Object?>.from(
        definitions['snapshot.remote.collect.request']!
            as Map<Object?, Object?>,
      ),
    );
    final options = const CockpitSnapshotOptions.forensic().copyWith(
      networkQuery: const CockpitNetworkQuery(
        id: '37',
        before: '36',
        method: 'POST',
        uriContains: '/sync',
        onlyFailures: true,
        statusCodeAtLeast: 500,
      ),
      runtimeQuery: const CockpitRuntimeQuery(
        onlyErrors: true,
        messageContains: 'RenderFlex',
      ),
    );

    expect(
      schema.validate(<String, Object?>{
        'sessionId': 'session-1',
        'snapshotOptions': options.toJson(),
      }).isValid,
      isTrue,
    );
    expect(
      schema.validate(<String, Object?>{
        'sessionId': 'session-1',
        'snapshotOptions': const <String, Object?>{'includeSemantics': true},
      }).isValid,
      isFalse,
    );
  });

  test('recording schema matches the public protocol model', () {
    final definitions = Map<String, Object?>.from(
      CockpitSupervisorOperationSchema.document()[r'$defs']!
          as Map<Object?, Object?>,
    );
    final schema = JsonSchema.create(
      Map<String, Object?>.from(
        definitions['recording.start.request']! as Map<Object?, Object?>,
      ),
    );
    final request = CockpitRecordingRequest(
      purpose: CockpitRecordingPurpose.acceptance,
      name: 'release-proof',
      mode: CockpitRecordingMode.full,
      layer: CockpitRecordingLayer.system,
      allowFallback: false,
      attachToStep: true,
      tailStabilizationDelay: const Duration(milliseconds: 1600),
    );

    expect(
      schema.validate(<String, Object?>{
        'sessionId': 'session-1',
        'recording': request.toJson(),
      }).isValid,
      isTrue,
    );
    expect(
      schema.validate(<String, Object?>{
        'sessionId': 'session-1',
        'recording': <String, Object?>{...request.toJson(), 'mode': 'maximum'},
      }).isValid,
      isFalse,
    );
  });

  test('recorder operations catalog and schemas match the worker proxy', () {
    final definitions = Map<String, Object?>.from(
      CockpitSupervisorOperationSchema.document()[r'$defs']!
          as Map<Object?, Object?>,
    );
    JsonSchema request(String kind) => JsonSchema.create(
      Map<String, Object?>.from(
        definitions['$kind.request']! as Map<Object?, Object?>,
      ),
    );
    JsonSchema response(String kind) => JsonSchema.create(
      Map<String, Object?>.from(
        definitions['$kind.response']! as Map<Object?, Object?>,
      ),
    );

    for (final kind in const <String>[
      'recorder.start',
      'recorder.pause',
      'recorder.resume',
      'recorder.stop',
      'recorder.export',
      'recorder.get',
      'recorder.steps',
    ]) {
      final metadata = CockpitSupervisorOperationCatalog.require(kind);
      final descriptor = metadata.descriptor;
      expect(descriptor.scope, CockpitOperationScope.workspace, reason: kind);
      final readOnly = kind == 'recorder.get' || kind == 'recorder.steps';
      expect(
        descriptor.mutationClass,
        readOnly
            ? CockpitMutationClass.readOnly
            : CockpitMutationClass.mutating,
        reason: kind,
      );
      expect(
        descriptor.idempotency,
        readOnly
            ? CockpitIdempotencyBehavior.optional
            : CockpitIdempotencyBehavior.required,
        reason: kind,
      );
      expect(
        metadata.requiresExplicitAuthorization,
        const <String>{
          'recorder.start',
          'recorder.pause',
          'recorder.resume',
          'recorder.stop',
          'recorder.export',
        }.contains(kind),
        reason: kind,
      );
      // Every request is session-scoped and rejects unknown inputs.
      expect(
        request(
          kind,
        ).validate(<String, Object?>{'sessionId': 'session-1'}).isValid,
        isTrue,
        reason: kind,
      );
      expect(
        request(kind).validate(const <String, Object?>{}).isValid,
        isFalse,
        reason: kind,
      );
    }

    // The optional inputs carry exact bounds.
    final start = request('recorder.start');
    expect(
      start.validate(<String, Object?>{
        'sessionId': 'session-1',
        'name': 'checkout flow',
      }).isValid,
      isTrue,
    );
    expect(
      start.validate(<String, Object?>{
        'sessionId': 'session-1',
        'name': 'x' * 257,
      }).isValid,
      isFalse,
    );
    final steps = request('recorder.steps');
    expect(
      steps.validate(<String, Object?>{
        'sessionId': 'session-1',
        'after': 0,
      }).isValid,
      isTrue,
    );
    for (final after in const <Object?>[-1, 1000001, '4']) {
      expect(
        steps.validate(<String, Object?>{
          'sessionId': 'session-1',
          'after': after,
        }).isValid,
        isFalse,
        reason: 'after=$after',
      );
    }

    // The response schemas accept the payloads the worker returns, including
    // the minimal idle session and the sanitizer's session identity rewrite.
    const session = <String, Object?>{
      'sessionId': 'session-1',
      'phase': 'recording',
      'startedAt': '2026-10-07T09:00:00.000Z',
      'pausedAt': '2026-10-07T09:01:00.000Z',
      'stepCount': 2,
      'unresolvedCount': 1,
    };
    const step = <String, Object?>{
      'stepId': 's1',
      'kind': 'tap',
      'locatorCandidates': <Object?>[
        <String, Object?>{'kind': 'key', 'selector': '@save', 'score': 4},
      ],
      'phase': 'recording',
      'unresolved': false,
      'recordedAt': '2026-10-07T09:00:00.000Z',
    };
    for (final kind in const <String>[
      'recorder.start',
      'recorder.pause',
      'recorder.resume',
      'recorder.get',
    ]) {
      expect(response(kind).validate(session).isValid, isTrue, reason: kind);
    }
    expect(
      response(
        'recorder.get',
      ).validate(const <String, Object?>{'phase': 'idle'}).isValid,
      isTrue,
    );
    expect(
      response('recorder.stop').validate(const <String, Object?>{
        'session': session,
        'steps': <Object?>[step],
      }).isValid,
      isTrue,
    );
    expect(
      response('recorder.steps').validate(const <String, Object?>{
        'steps': <Object?>[step],
        'total': 2,
      }).isValid,
      isTrue,
    );
    expect(
      response('recorder.export').validate(<String, Object?>{
        'session': session,
        'steps': const <Object?>[step],
        'caseDocument': <String, Object?>{
          'id': 'recorded-r1',
          'schemaVersion': 'cockpit.test/v2',
        },
        'caseYaml': 'schemaVersion: cockpit.test/v2\nid: recorded-r1\n',
      }).isValid,
      isTrue,
    );
  });

  test('system actions select exactly one target identity', () {
    final definitions = Map<String, Object?>.from(
      CockpitSupervisorOperationSchema.document()[r'$defs']!
          as Map<Object?, Object?>,
    );
    final schema = JsonSchema.create(
      Map<String, Object?>.from(
        definitions['system.action.request']! as Map<Object?, Object?>,
      ),
    );

    expect(
      schema.validate(<String, Object?>{
        'sessionId': 'session-1',
        'action': 'dismissSystemDialog',
      }).isValid,
      isTrue,
    );
    expect(
      schema.validate(<String, Object?>{
        'targetId': 'target-1',
        'action': 'dismissSystemDialog',
      }).isValid,
      isTrue,
    );
    expect(
      schema.validate(<String, Object?>{
        'sessionId': 'session-1',
        'targetId': 'target-1',
        'action': 'dismissSystemDialog',
      }).isValid,
      isFalse,
    );
    expect(
      schema.validate(<String, Object?>{
        'action': 'dismissSystemDialog',
      }).isValid,
      isFalse,
    );
    final actionSchema =
        (Map<String, Object?>.from(
                  definitions['system.action.request']!
                      as Map<Object?, Object?>,
                )['properties']!
                as Map<String, Object?>)['action']!
            as Map<String, Object?>;
    expect(
      (actionSchema['enum']! as List<Object?>).cast<String>(),
      CockpitSystemControlAction.values
          .map((action) => action.name)
          .toList(growable: false),
    );
  });

  test('target registration schema matches worker admission', () {
    final definitions = Map<String, Object?>.from(
      CockpitSupervisorOperationSchema.document()[r'$defs']!
          as Map<Object?, Object?>,
    );
    final schema = JsonSchema.create(
      Map<String, Object?>.from(
        definitions['target.register.request']! as Map<Object?, Object?>,
      ),
    );
    final valid = <String, Object?>{
      'platform': 'ios',
      'deviceId': 'simulator-1',
      'targetKind': 'nativeApp',
      'appId': 'com.example.app',
      'wdaUrl': 'http://127.0.0.1:8100',
    };

    expect(schema.validate(valid).isValid, isTrue);
    expect(
      schema.validate(<String, Object?>{...valid}..remove('appId')).isValid,
      isFalse,
    );
    expect(
      schema.validate(<String, Object?>{
        ...valid,
        'platform': 'p' * 33,
      }).isValid,
      isFalse,
    );
    expect(
      schema.validate(<String, Object?>{...valid, 'appId': '   '}).isValid,
      isFalse,
    );
    expect(
      schema.validate(<String, Object?>{
        ...valid,
        'wdaUrl': 'ftp://127.0.0.1:8100',
      }).isValid,
      isFalse,
    );
    expect(
      schema.validate(<String, Object?>{
        'platform': 'web',
        'deviceId': 'chrome',
        'targetKind': 'browserPage',
        'appId': 'Google Chrome',
        'cdpUrl': 'ws://127.0.0.1:9222/devtools/page/1',
      }).isValid,
      isTrue,
    );
    expect(
      schema.validate(<String, Object?>{
        'platform': 'web',
        'deviceId': 'chrome',
        'targetKind': 'browserPage',
        'appId': 'Google Chrome',
        'cdpUrl': 'ftp://127.0.0.1/page/1',
      }).isValid,
      isFalse,
    );
  });

  test('run operation schema keeps envelope identities out of input', () {
    final definitions = Map<String, Object?>.from(
      CockpitSupervisorOperationSchema.document()[r'$defs']!
          as Map<Object?, Object?>,
    );
    for (final kind in <String>['case.run', 'suite.run']) {
      final schema = JsonSchema.create(
        Map<String, Object?>.from(
          definitions['$kind.request']! as Map<Object?, Object?>,
        ),
      );
      final documentField = kind == 'case.run' ? 'caseId' : 'suiteId';
      final valid = <String, Object?>{
        'source': <String, Object?>{
          'kind': 'indexed',
          'reference': <String, Object?>{
            'documentId': 'document-1',
            documentField: 'authored-1',
            'documentSha256': '0' * 64,
          },
        },
        'inputs': <String, Object?>{},
      };
      expect(schema.validate(valid).isValid, isTrue, reason: kind);
      expect(
        schema.validate(<String, Object?>{
          ...valid,
          'workspaceId': 'workspace-1',
        }).isValid,
        isFalse,
        reason: kind,
      );
      expect(
        schema.validate(<String, Object?>{
          ...valid,
          'idempotencyKey': 'duplicate-envelope-value',
        }).isValid,
        isFalse,
        reason: kind,
      );
    }
  });

  test('Flutter viewport schema exposes and enforces exact bounds', () {
    final document = CockpitSupervisorOperationSchema.document();
    final definitions = Map<String, Object?>.from(
      document[r'$defs']! as Map<Object?, Object?>,
    );
    final schema = Map<String, Object?>.from(
      definitions['viewport.set.request']! as Map<Object?, Object?>,
    );
    final compiled = JsonSchema.create(schema);

    expect(schema['x-cockpit-precision'], 'exact');
    expect(
      compiled.validate(<String, Object?>{
        'sessionId': 'session-1',
        'width': 800,
        'height': 600,
      }).isValid,
      isTrue,
    );
    expect(
      compiled.validate(<String, Object?>{
        'sessionId': 'session-1',
        'width': 199,
        'height': 600,
      }).isValid,
      isFalse,
    );
    expect(
      compiled.validate(<String, Object?>{
        'sessionId': 'session-1',
        'width': 800,
        'height': 600,
        'guessedField': true,
      }).isValid,
      isFalse,
    );
  });

  test('world schemas describe apply, clear, and status operations', () {
    final definitions = Map<String, Object?>.from(
      CockpitSupervisorOperationSchema.document()[r'$defs']!
          as Map<Object?, Object?>,
    );
    Map<String, Object?> definition(String name) =>
        Map<String, Object?>.from(definitions[name]! as Map<Object?, Object?>);
    final apply = JsonSchema.create(definition('world.apply.request'));
    final response = JsonSchema.create(definition('world.apply.response'));

    final valid = <String, Object?>{
      'sessionId': 'session-1',
      'schemaVersion': cockpitWorldSchemaVersion,
      'world': 'checkout-error',
      'http': <Object?>[
        <String, Object?>{
          'id': 'cart-500',
          'method': 'GET',
          'path': '/api/cart*',
          'host': 'api.test:8080',
          'query': <String, Object?>{'page': '2'},
          'status': 500,
          'delayMs': 300,
          'times': 1,
          'json': <String, Object?>{'message': 'upstream unavailable'},
        },
      ],
    };
    expect(apply.validate(valid).isValid, isTrue);
    final withoutName = Map<String, Object?>.from(valid)..remove('world');
    expect(apply.validate(withoutName).isValid, isFalse);
    expect(
      apply.validate(<String, Object?>{
        ...valid,
        'http': <Object?>[
          <String, Object?>{'id': 'a', 'path': '/a', 'guessed': true},
        ],
      }).isValid,
      isFalse,
    );
    expect(
      apply.validate(<String, Object?>{
        ...valid,
        'http': <Object?>[
          for (var index = 0; index <= cockpitWorldRuleMaximumCount; index += 1)
            <String, Object?>{'id': 'rule-$index', 'path': '/r'},
        ],
      }).isValid,
      isFalse,
    );

    expect(
      apply.validate(<String, Object?>{...valid, 'persist': false}).isValid,
      isTrue,
    );
    expect(
      apply.validate(<String, Object?>{...valid, 'persist': 'false'}).isValid,
      isFalse,
    );

    final clear = JsonSchema.create(definition('world.clear.request'));
    for (final input in const <Map<String, Object?>>[
      <String, Object?>{'sessionId': 'session-1'},
      <String, Object?>{'sessionId': 'session-1', 'persist': true},
      <String, Object?>{'sessionId': 'session-1', 'persist': false},
      <String, Object?>{'targetId': 'target-1'},
    ]) {
      expect(clear.validate(input).isValid, isTrue, reason: '$input');
    }
    expect(
      clear.validate(<String, Object?>{
        'sessionId': 'session-1',
        'targetId': 'target-1',
      }).isValid,
      isFalse,
    );
    expect(
      clear.validate(<String, Object?>{
        'sessionId': 'session-1',
        'persist': 0,
      }).isValid,
      isFalse,
    );

    expect(
      response.validate(<String, Object?>{
        'changed': true,
        'active': true,
        'world': 'checkout-error',
        'rules': <Object?>[
          <String, Object?>{'id': 'cart-500', 'transport': 'http', 'hits': 0},
        ],
      }).isValid,
      isTrue,
    );
    expect(
      response.validate(<String, Object?>{
        'changed': false,
        'active': false,
      }).isValid,
      isTrue,
    );
    expect(
      response.validate(<String, Object?>{'world': 'checkout-error'}).isValid,
      isFalse,
    );

    final statusRequest = JsonSchema.create(definition('world.status.request'));
    expect(
      statusRequest.validate(<String, Object?>{
        'sessionId': 'session-1',
      }).isValid,
      isTrue,
    );
  });

  test('network schemas accept numeric IDs and every bounded query field', () {
    final definitions = Map<String, Object?>.from(
      CockpitSupervisorOperationSchema.document()[r'$defs']!
          as Map<Object?, Object?>,
    );
    final read = JsonSchema.create(
      Map<String, Object?>.from(
        definitions['network.read.request']! as Map<Object?, Object?>,
      ),
    );
    final body = JsonSchema.create(
      Map<String, Object?>.from(
        definitions['network.body.request']! as Map<Object?, Object?>,
      ),
    );

    expect(
      read.validate(<String, Object?>{
        'sessionId': 'session-1',
        'id': '37',
        'includeEntries': true,
        'maxEntries': 12,
        'maxEndpointSummaries': 8,
      }).isValid,
      isTrue,
    );
    expect(
      body.validate(<String, Object?>{
        'sessionId': 'session-1',
        'requestId': '37',
        'body': 'both',
        'raw': false,
      }).isValid,
      isTrue,
    );
    expect(
      read.validate(<String, Object?>{
        'sessionId': 'session-1',
        'id': 'request-37',
      }).isValid,
      isFalse,
    );
  });

  test('wait idle schema matches the task command timeout contract', () {
    final definitions = Map<String, Object?>.from(
      CockpitSupervisorOperationSchema.document()[r'$defs']!
          as Map<Object?, Object?>,
    );
    for (final kind in <String>['ui.waitIdle', 'ui.remote.waitIdle']) {
      final descriptor = CockpitSupervisorOperationCatalog.allOperations
          .singleWhere((item) => item.kind == kind);
      final schema = Map<String, Object?>.from(
        definitions['$kind.request']! as Map<Object?, Object?>,
      );
      final properties = Map<String, Object?>.from(
        schema['properties']! as Map<Object?, Object?>,
      );
      final timeout = Map<String, Object?>.from(
        properties['timeoutMs']! as Map<Object?, Object?>,
      );
      final quiet = Map<String, Object?>.from(
        properties['quietWindowMs']! as Map<Object?, Object?>,
      );

      expect(descriptor.defaultTimeoutMs, 30000, reason: kind);
      expect(descriptor.maximumTimeoutMs, 300000, reason: kind);
      expect(timeout['default'], 30000, reason: kind);
      expect(timeout['maximum'], 300000, reason: kind);
      expect(quiet['default'], 500, reason: kind);
      expect(quiet['minimum'], 50, reason: kind);
      expect(quiet['maximum'], 60000, reason: kind);
      expect(
        JsonSchema.create(schema).validate(<String, Object?>{
          'sessionId': 'session-1',
          'quietWindowMs': 60000,
          'timeoutMs': 120000,
          'includeNetworkIdle': false,
        }).isValid,
        isTrue,
        reason: kind,
      );
      expect(
        JsonSchema.create(schema).validate(<String, Object?>{
          'sessionId': 'session-1',
          'timeoutMs': 300001,
        }).isValid,
        isFalse,
        reason: kind,
      );
    }
  });
  test('launch request schemas carry the authentication pair contract', () {
    final definitions = Map<String, Object?>.from(
      CockpitSupervisorOperationSchema.document()[r'$defs']!
          as Map<Object?, Object?>,
    );
    for (final kind in <String>[
      'app.launch',
      'target.launch',
      'session.remote.launch',
      'session.development.launch',
    ]) {
      final schema = JsonSchema.create(
        Map<String, Object?>.from(
          definitions['$kind.request']! as Map<Object?, Object?>,
        ),
      );
      final bare = <String, Object?>{'targetId': 'target-1'};
      expect(schema.validate(bare).isValid, isTrue, reason: kind);
      expect(
        schema.validate(<String, Object?>{
          ...bare,
          'authenticationEnabled': true,
          'authToken': 'wire-dev-auth-token',
        }).isValid,
        isTrue,
        reason: kind,
      );
      for (final token in <Object?>['', 42, 'x' * 257]) {
        expect(
          schema.validate(<String, Object?>{
            ...bare,
            'authenticationEnabled': true,
            'authToken': token,
          }).isValid,
          isFalse,
          reason: '$kind authToken=$token',
        );
      }
      expect(
        schema.validate(<String, Object?>{
          ...bare,
          'authToken': 'wire-dev-auth-token',
        }).isValid,
        isTrue,
        reason: '$kind token without the flag stays structurally valid',
      );
    }
  });
}
