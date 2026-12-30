import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:cockpit/src/worker/cockpit_worker_logger.dart';
import 'package:cockpit/src/worker/cockpit_worker_secret_resolver.dart';
import 'package:cockpit/src/test/cockpit_test_secret_resolver.dart';
import 'package:test/test.dart';

void main() {
  test(
    'bounds unterminated and malformed stderr at the byte boundary',
    () async {
      final input = StreamController<List<int>>();
      final lines = input.stream
          .transform(const CockpitBoundedUtf8LineFramer(maximumBytes: 256))
          .toList();
      input.add(<int>[...List<int>.filled(400, 0x61), 0x0a]);
      input.add(<int>[0xff, 0xfe, 0x0a]);
      await input.close();

      final framed = await lines;
      expect(framed, hasLength(2));
      expect(utf8.encode(framed.first.text), hasLength(256));
      expect(framed.first.truncated, isTrue);
      expect(framed.last.text, contains('\uFFFD'));
      expect(framed.last.truncated, isFalse);
    },
  );

  test('resolved environment secrets are allowlisted and redacted', () async {
    final temporary = await Directory.systemTemp.createTemp(
      'cockpit-worker-log-',
    );
    final logFile = File('${temporary.path}/worker.log');
    final sink = logFile.openWrite();
    final redactor = CockpitWorkerLogRedactor();
    final logger = CockpitWorkerLogger(
      stderrSink: sink,
      redactor: redactor,
      utcNow: () => DateTime.utc(2026, 7, 22),
    );
    final resolver = CockpitAllowedWorkerSecretResolver(
      providers: <CockpitWorkerSecretProvider>[
        CockpitEnvironmentSecretProvider(
          allowedNames: const <String>['API_TOKEN'],
          environment: const <String, String>{
            'API_TOKEN': 'plaintext-secret-value',
            'OTHER_TOKEN': 'must-not-resolve',
          },
        ),
      ],
      allowedProviderIds: const <String>['env'],
      redactor: redactor,
    );
    addTearDown(() async {
      await sink.close();
      await temporary.delete(recursive: true);
    });

    expect(await resolver.resolve('env:API_TOKEN'), 'plaintext-secret-value');
    logger.log(
      'error',
      'dispatch failed for plaintext-secret-value',
      fields: const <String, Object?>{
        'authorization': 'Bearer plaintext-secret-value',
      },
    );
    await sink.flush();
    final contents = await logFile.readAsString();
    expect(contents, isNot(contains('plaintext-secret-value')));
    expect(contents, contains(CockpitWorkerLogRedactor.redacted));
    await expectLater(
      resolver.resolve('env:OTHER_TOKEN'),
      throwsA(isA<CockpitTestSecretResolutionException>()),
    );
  });

  test('structured secret references survive document redaction', () {
    final redactor = CockpitWorkerLogRedactor();

    expect(
      redactor.redact(const <String, Object?>{
        'password': <String, Object?>{
          'source': 'secret',
          'type': 'string',
          'reference': 'env:COCKPIT_TEST_PASSWORD',
        },
        'token': 'plaintext-value',
      }),
      <String, Object?>{
        'password': <String, Object?>{
          'source': 'secret',
          'type': 'string',
          'reference': 'env:COCKPIT_TEST_PASSWORD',
        },
        'token': CockpitWorkerLogRedactor.redacted,
      },
    );
  });

  test('yolo environment provider resolves any valid explicit name', () async {
    final provider = CockpitEnvironmentSecretProvider(
      allowedNames: const <String>[],
      allowAllNames: true,
      environment: const <String, String>{'DYNAMIC_SECRET': 'value'},
    );

    expect(await provider.resolve('DYNAMIC_SECRET'), 'value');
    await expectLater(
      provider.resolve('../invalid'),
      throwsA(isA<CockpitTestSecretResolutionException>()),
    );
  });

  test(
    'redacts expanded credential keys, inline assignments, and token prefixes',
    () {
      final redactor = CockpitWorkerLogRedactor();
      final payload =
          redactor.redact(const <String, Object?>{
                'access_key': 'ak-secret',
                'signature': 'sig-value',
                'hmac': 'hmac-value',
                'csrf': 'csrf-value',
                'xsrf': 'xsrf-value',
                'passwd': 'pw-value',
                'credential': 'cred-value',
                'pwd': 'pwd-value',
                'jwt': 'jwt-value',
                'note':
                    'ghp_1234567890abcdef ghs_abcdef1234567890 '
                    'github_pat_1234567890abcdef AKIAIOSFODNN7EXAMPLE '
                    'eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiIxMjM0NTYifQ.signaturevalue '
                    'csrf=mycsrf123',
              })!
              as Map<String, Object?>;

      for (final key in const <String>[
        'access_key',
        'signature',
        'hmac',
        'csrf',
        'xsrf',
        'passwd',
        'credential',
        'pwd',
        'jwt',
      ]) {
        expect(payload[key], CockpitWorkerLogRedactor.redacted, reason: key);
      }
      final note = payload['note']! as String;
      expect(note, isNot(contains('ghp_1234567890abcdef')));
      expect(note, isNot(contains('ghs_abcdef1234567890')));
      expect(note, isNot(contains('github_pat_1234567890abcdef')));
      expect(note, isNot(contains('AKIAIOSFODNN7EXAMPLE')));
      expect(note, isNot(contains('eyJhbGciOiJIUzI1NiJ9')));
      expect(note, isNot(contains('mycsrf123')));
    },
  );

  test('ignores short sensitive values and isolates forked run redactors', () {
    final workerRedactor = CockpitWorkerLogRedactor(
      sensitiveValues: const <String>['123', 'worker-auth-secret'],
    );
    expect(
      workerRedactor.redactText('2026-01-23T12:34:56Z'),
      '2026-01-23T12:34:56Z',
    );
    expect(
      workerRedactor.redactText('token worker-auth-secret leaked'),
      'token [REDACTED] leaked',
    );

    final runOne = workerRedactor.fork();
    for (var index = 0; index < 4200; index += 1) {
      runOne.registerSensitiveValue('run-one-secret-$index');
    }
    expect(runOne.containsSensitiveValue('run-one-secret-10'), isTrue);
    expect(workerRedactor.containsSensitiveValue('run-one-secret-10'), isFalse);

    final runTwo = workerRedactor.fork();
    runTwo.registerSensitiveValue('run-two-secret-xyz');
    expect(runTwo.containsSensitiveValue('worker-auth-secret'), isTrue);
    expect(runTwo.containsSensitiveValue('run-one-secret-10'), isFalse);
    expect(() => runTwo.sensitiveByteScanner(), returnsNormally);
  });
}
