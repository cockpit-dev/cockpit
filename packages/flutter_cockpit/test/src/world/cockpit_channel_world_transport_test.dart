import 'dart:async';
import 'dart:ui' as ui;

import 'package:cockpit_protocol/cockpit_protocol.dart';
import 'package:flutter/services.dart';
import 'package:flutter_cockpit/src/world/cockpit_channel_world_transport.dart';
import 'package:flutter_cockpit/src/world/cockpit_widgets_flutter_binding.dart';
import 'package:flutter_cockpit/src/world/cockpit_world_asset_store.dart';
import 'package:flutter_test/flutter_test.dart';

final class _RecordingDelegateMessenger extends BinaryMessenger {
  final List<(String channel, ByteData? message)> sent =
      <(String, ByteData?)>[];
  final Map<String, MessageHandler> handlers = <String, MessageHandler>{};

  ByteData? Function(String channel, ByteData? message)? onSend;

  @override
  Future<ByteData?> send(String channel, ByteData? message) async {
    sent.add((channel, message));
    return onSend?.call(channel, message);
  }

  @override
  void setMessageHandler(String channel, MessageHandler? handler) {
    if (handler == null) {
      handlers.remove(channel);
    } else {
      handlers[channel] = handler;
    }
  }

  @override
  Future<void> handlePlatformMessage(
    String channel,
    ByteData? data,
    ui.PlatformMessageResponseCallback? callback,
  ) async {
    final handler = handlers[channel];
    final reply = handler == null ? null : await handler(data);
    callback?.call(reply);
  }
}

final class _TestDefaultBinaryMessengerHost
    implements CockpitPlatformChannelMockHost {
  _TestDefaultBinaryMessengerHost(this._messenger);

  final TestDefaultBinaryMessenger _messenger;

  @override
  void setOutboundHandler(
    String channel,
    CockpitPlatformChannelHandler? handler,
  ) {
    _messenger.setMockMessageHandler(channel, handler);
  }

  @override
  Future<void> sendInboundMessage(String channel, ByteData? data) {
    return _messenger.handlePlatformMessage(channel, data, (ByteData? _) {});
  }
}

CockpitWorld _worldWithChannels(List<CockpitWorldChannelRule> rules) =>
    CockpitWorld(world: 'channel-test', channel: rules);

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  final assets = CockpitWorldAssetStore();

  group('CockpitInterceptingBinaryMessenger & blocklist', () {
    test('rejects every blocked system channel and prefix', () {
      final delegate = _RecordingDelegateMessenger();
      final messenger = CockpitInterceptingBinaryMessenger(delegate);

      for (final blocked in <String>[
        ...cockpitWorldBlockedChannels,
        'dev.cockpit.control',
        'dev.cockpit.remote.bridge',
      ]) {
        expect(
          () => messenger.setOutboundHandler(blocked, (_) => null),
          throwsArgumentError,
          reason: 'Expected $blocked to be rejected for outbound interception',
        );
        expect(
          () => messenger.dispatchInbound(blocked, null),
          throwsArgumentError,
          reason: 'Expected $blocked to be rejected for inbound injection',
        );
        // Clearing a blocked channel is a safe no-op.
        messenger.setOutboundHandler(blocked, null);
      }
    });

    test(
      'intercepts outbound calls and falls through when returning null',
      () async {
        final delegate = _RecordingDelegateMessenger()
          ..onSend = (_, _) => const StringCodec().encodeMessage('real');
        final messenger = CockpitInterceptingBinaryMessenger(delegate);

        messenger.setOutboundHandler('app/echo', (message) {
          final decoded = const StringCodec().decodeMessage(message);
          if (decoded == 'mock') {
            return Future<ByteData?>.value(
              const StringCodec().encodeMessage('fake'),
            );
          }
          return null;
        });

        final mocked = const StringCodec().decodeMessage(
          await messenger.send(
            'app/echo',
            const StringCodec().encodeMessage('mock'),
          ),
        );
        expect(mocked, 'fake');
        expect(delegate.sent, isEmpty);

        final passed = const StringCodec().decodeMessage(
          await messenger.send(
            'app/echo',
            const StringCodec().encodeMessage('real'),
          ),
        );
        expect(passed, 'real');
        expect(delegate.sent, hasLength(1));

        messenger.setOutboundHandler('app/echo', null);
        final afterClear = const StringCodec().decodeMessage(
          await messenger.send(
            'app/echo',
            const StringCodec().encodeMessage('mock'),
          ),
        );
        expect(afterClear, 'real');
        expect(delegate.sent, hasLength(2));
      },
    );

    test(
      'CockpitWidgetsFlutterBinding.ensureInitialized rejects other bindings',
      () {
        expect(
          CockpitWidgetsFlutterBinding.ensureInitialized,
          throwsA(
            isA<StateError>().having(
              (e) => e.message,
              'message',
              contains('TestWidgetsFlutterBinding'),
            ),
          ),
        );
      },
    );
  });

  group('CockpitChannelWorldTransport (intercepting messenger)', () {
    late _RecordingDelegateMessenger delegate;
    late CockpitInterceptingBinaryMessenger messenger;
    late CockpitChannelWorldTransport transport;

    setUp(() {
      delegate = _RecordingDelegateMessenger();
      messenger = CockpitInterceptingBinaryMessenger(
        delegate,
        inboundDispatcher: (channel, data) {
          final handler = delegate.handlers[channel];
          if (handler == null) {
            return Future<void>.value();
          }
          return handler(data)?.then((_) {}) ?? Future<void>.value();
        },
      );
      transport = CockpitChannelWorldTransport(messenger: messenger);
    });

    tearDown(() async {
      await transport.dispose();
    });

    test(
      'standard MethodChannel handles argsMatch, null result, errors, hits, and passthrough',
      () async {
        delegate.onSend = (channel, message) {
          final call = const StandardMethodCodec().decodeMethodCall(message);
          return const StandardMethodCodec().encodeSuccessEnvelope(
            'delegate:${call.method}',
          );
        };

        await transport.apply(
          _worldWithChannels(<CockpitWorldChannelRule>[
            CockpitWorldChannelRule(
              id: 'get-token',
              name: 'app/storage',
              method: 'get',
              argsMatch: const <String, Object?>{
                'key': 'token',
                'scopes': <Object?>['read'],
              },
              result: 'tok_123',
            ),
            CockpitWorldChannelRule(
              id: 'get-missing',
              name: 'app/storage',
              method: 'get',
              argsMatch: const <String, Object?>{'key': 'missing'},
              result: null,
            ),
            CockpitWorldChannelRule(
              id: 'denied',
              name: 'app/storage',
              method: 'delete',
              error: CockpitWorldChannelError(
                code: 'DENIED',
                message: 'No permission',
                details: const <String, Object?>{'reason': 'readonly'},
              ),
            ),
          ]),
          assets,
        );

        final channel = MethodChannel(
          'app/storage',
          const StandardMethodCodec(),
          messenger,
        );

        expect(
          await channel.invokeMethod<String>('get', <String, Object?>{
            'key': 'token',
            'scopes': <String>['write', 'read'],
            'extra': true,
          }),
          'tok_123',
        );
        expect(
          await channel.invokeMethod<Object?>('get', <String, Object?>{
            'key': 'missing',
          }),
          isNull,
        );
        await expectLater(
          channel.invokeMethod<void>('delete'),
          throwsA(
            isA<PlatformException>()
                .having((e) => e.code, 'code', 'DENIED')
                .having((e) => e.message, 'message', 'No permission')
                .having((e) => e.details, 'details', const <Object?, Object?>{
                  'reason': 'readonly',
                }),
          ),
        );

        // Non-matching method and non-matching args fall through to delegate.
        expect(await channel.invokeMethod<String>('set'), 'delegate:set');
        expect(
          await channel.invokeMethod<String>('get', <String, Object?>{
            'key': 'other',
          }),
          'delegate:get',
        );
        expect(delegate.sent, hasLength(2));

        expect(
          transport.ruleStates.map((s) => (s.id, s.hits)).toList(),
          const <(String, int)>[
            ('get-token', 1),
            ('get-missing', 1),
            ('denied', 1),
          ],
        );

        await transport.apply(null, assets);
        expect(transport.ruleStates, isEmpty);
        expect(
          await channel.invokeMethod<String>('get', <String, Object?>{
            'key': 'token',
          }),
          'delegate:get',
        );
      },
    );

    test('supports json and string codecs', () async {
      delegate.onSend = (_, _) => const StringCodec().encodeMessage('fallback');

      await transport.apply(
        _worldWithChannels(<CockpitWorldChannelRule>[
          CockpitWorldChannelRule(
            id: 'json-ok',
            name: 'app/json',
            codec: CockpitWorldChannelCodec.json,
            method: 'profile',
            argsMatch: const <String, Object?>{'id': 7},
            result: const <String, Object?>{'name': 'Ada'},
          ),
          CockpitWorldChannelRule(
            id: 'json-err',
            name: 'app/json',
            codec: CockpitWorldChannelCodec.json,
            method: 'fail',
            error: CockpitWorldChannelError(code: 'E_JSON', message: 'boom'),
          ),
          CockpitWorldChannelRule(
            id: 'str-ok',
            name: 'app/string',
            codec: CockpitWorldChannelCodec.string,
            method: 'ping',
            result: 'pong',
          ),
          CockpitWorldChannelRule(
            id: 'str-err',
            name: 'app/string',
            codec: CockpitWorldChannelCodec.string,
            method: 'deny',
            error: CockpitWorldChannelError(code: 'E_STR', message: 'nope'),
          ),
        ]),
        assets,
      );

      final jsonChannel = MethodChannel(
        'app/json',
        const JSONMethodCodec(),
        messenger,
      );
      expect(
        await jsonChannel.invokeMethod<Map<Object?, Object?>>(
          'profile',
          <String, Object?>{'id': 7, 'verbose': true},
        ),
        const <String, Object?>{'name': 'Ada'},
      );
      await expectLater(
        jsonChannel.invokeMethod<void>('fail'),
        throwsA(
          isA<PlatformException>().having((e) => e.code, 'code', 'E_JSON'),
        ),
      );

      final stringChannel = BasicMessageChannel<String>(
        'app/string',
        const StringCodec(),
        binaryMessenger: messenger,
      );
      expect(await stringChannel.send('ping'), 'pong');
      expect(await stringChannel.send('other'), 'fallback');
      await expectLater(
        stringChannel.send('deny'),
        throwsA(
          isA<PlatformException>().having((e) => e.code, 'code', 'E_STR'),
        ),
      );
    });

    test(
      'validates conflicting channel rules without dropping active state',
      () async {
        await transport.apply(
          _worldWithChannels(<CockpitWorldChannelRule>[
            CockpitWorldChannelRule(
              id: 'active',
              name: 'app/cfg',
              method: 'get',
              result: 'v1',
            ),
          ]),
          assets,
        );

        await expectLater(
          transport.apply(
            _worldWithChannels(<CockpitWorldChannelRule>[
              CockpitWorldChannelRule(
                id: 'r1',
                name: 'app/cfg',
                codec: CockpitWorldChannelCodec.standard,
                method: 'get',
                result: 'v2',
              ),
              CockpitWorldChannelRule(
                id: 'r2',
                name: 'app/cfg',
                codec: CockpitWorldChannelCodec.json,
                method: 'set',
                result: true,
              ),
            ]),
            assets,
          ),
          throwsFormatException,
        );

        await expectLater(
          transport.apply(
            _worldWithChannels(<CockpitWorldChannelRule>[
              CockpitWorldChannelRule(
                id: 'r1',
                name: 'app/cfg',
                kind: CockpitWorldChannelKind.method,
                method: 'get',
                result: 'v2',
              ),
              CockpitWorldChannelRule(
                id: 'r2',
                name: 'app/cfg',
                kind: CockpitWorldChannelKind.eventStream,
                events: <CockpitWorldChannelEvent>[
                  CockpitWorldChannelEvent.value('hi'),
                ],
              ),
            ]),
            assets,
          ),
          throwsFormatException,
        );

        await expectLater(
          transport.apply(
            _worldWithChannels(<CockpitWorldChannelRule>[
              CockpitWorldChannelRule(
                id: 's1',
                name: 'app/events',
                kind: CockpitWorldChannelKind.eventStream,
                events: <CockpitWorldChannelEvent>[
                  CockpitWorldChannelEvent.value(1),
                ],
              ),
              CockpitWorldChannelRule(
                id: 's2',
                name: 'app/events',
                kind: CockpitWorldChannelKind.eventStream,
                events: <CockpitWorldChannelEvent>[
                  CockpitWorldChannelEvent.value(2),
                ],
              ),
            ]),
            assets,
          ),
          throwsFormatException,
        );

        // Previously installed rule stays active after rejected applies.
        final channel = MethodChannel(
          'app/cfg',
          const StandardMethodCodec(),
          messenger,
        );
        expect(await channel.invokeMethod<String>('get'), 'v1');
      },
    );

    test('reports unsupported when no compatible host exists', () async {
      final unsupported = CockpitChannelWorldTransport(messenger: delegate);
      expect(unsupported.isSupported, isFalse);
      await unsupported.apply(null, assets);
      await expectLater(
        unsupported.apply(
          _worldWithChannels(<CockpitWorldChannelRule>[
            CockpitWorldChannelRule(
              id: 'r1',
              name: 'app/cfg',
              method: 'get',
              result: 1,
            ),
          ]),
          assets,
        ),
        throwsStateError,
      );
    });
  });

  group('CockpitChannelWorldTransport (TestDefaultBinaryMessenger adapter)', () {
    late CockpitChannelWorldTransport transport;

    setUp(() {
      transport = CockpitChannelWorldTransport(
        host: _TestDefaultBinaryMessengerHost(binding.defaultBinaryMessenger),
      );
    });

    tearDown(() async {
      await transport.dispose();
    });

    testWidgets(
      'delivers EventChannel values and errors and cancels timers on cancel/clear',
      (tester) async {
        await transport.apply(
          _worldWithChannels(<CockpitWorldChannelRule>[
            CockpitWorldChannelRule(
              id: 'conn-stream',
              name: 'app/connectivity',
              kind: CockpitWorldChannelKind.eventStream,
              events: <CockpitWorldChannelEvent>[
                CockpitWorldChannelEvent.value(const <String>['wifi']),
                CockpitWorldChannelEvent.value(const <String>[
                  'none',
                ], delayMs: 50),
                CockpitWorldChannelEvent.error(
                  CockpitWorldChannelError(
                    code: 'LOST',
                    message: 'disconnected',
                  ),
                  delayMs: 50,
                ),
              ],
            ),
          ]),
          assets,
        );

        const eventChannel = EventChannel('app/connectivity');
        final received = <Object?>[];
        final errors = <Object>[];

        final sub = eventChannel.receiveBroadcastStream().listen(
          received.add,
          onError: errors.add,
        );

        await tester.pump(Duration.zero);
        expect(received, const <Object?>[
          <Object?>['wifi'],
        ]);
        expect(errors, isEmpty);

        await tester.pump(const Duration(milliseconds: 50));
        expect(received, const <Object?>[
          <Object?>['wifi'],
          <Object?>['none'],
        ]);

        await tester.pump(const Duration(milliseconds: 50));
        expect(errors, hasLength(1));
        expect(
          errors.single,
          isA<PlatformException>()
              .having((e) => e.code, 'code', 'LOST')
              .having((e) => e.message, 'message', 'disconnected'),
        );
        expect(transport.ruleStates.single.hits, 1);

        unawaited(sub.cancel());
        await tester.pump(Duration.zero);

        // Re-subscribing with a long trailing delay and cancelling leaves zero pending timers.
        await transport.apply(
          _worldWithChannels(<CockpitWorldChannelRule>[
            CockpitWorldChannelRule(
              id: 'slow-stream',
              name: 'app/connectivity',
              codec: CockpitWorldChannelCodec.json,
              kind: CockpitWorldChannelKind.eventStream,
              events: <CockpitWorldChannelEvent>[
                CockpitWorldChannelEvent.value('first'),
                CockpitWorldChannelEvent.value('never', delayMs: 60000),
              ],
            ),
          ]),
          assets,
        );

        const jsonEventChannel = EventChannel(
          'app/connectivity',
          JSONMethodCodec(),
        );
        final jsonReceived = <Object?>[];
        final slowSub = jsonEventChannel.receiveBroadcastStream().listen(
          jsonReceived.add,
        );

        await tester.pump(Duration.zero);
        expect(jsonReceived, const <Object?>['first']);

        unawaited(slowSub.cancel());
        await tester.pump(const Duration(seconds: 60));
        expect(jsonReceived, const <Object?>['first']);

        // Clearing mid-stream cancels active timers immediately with zero leaks.
        final midSub = jsonEventChannel.receiveBroadcastStream().listen(
          jsonReceived.add,
        );
        await tester.pump(Duration.zero);
        await transport.apply(null, assets);
        await tester.pump(const Duration(seconds: 60));
        expect(jsonReceived, const <Object?>['first', 'first']);
        unawaited(midSub.cancel());
        await tester.pump(Duration.zero);
      },
    );

    testWidgets(
      'cancelling synchronously inside onData halts remaining events',
      (tester) async {
        await transport.apply(
          _worldWithChannels(<CockpitWorldChannelRule>[
            CockpitWorldChannelRule(
              id: 'sync-cancel',
              name: 'app/sync_cancel',
              kind: CockpitWorldChannelKind.eventStream,
              events: <CockpitWorldChannelEvent>[
                CockpitWorldChannelEvent.value('one'),
                CockpitWorldChannelEvent.value('two'),
              ],
            ),
          ]),
          assets,
        );

        final received = <Object?>[];
        late StreamSubscription<Object?> sub;
        sub = const EventChannel('app/sync_cancel')
            .receiveBroadcastStream()
            .listen((event) {
              received.add(event);
              unawaited(sub.cancel());
            });

        await tester.pump(Duration.zero);
        await tester.pump(const Duration(milliseconds: 20));
        expect(received, const <Object?>['one']);
      },
    );
  });
}
