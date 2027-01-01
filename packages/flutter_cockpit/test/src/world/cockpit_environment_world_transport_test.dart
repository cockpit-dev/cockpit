import 'package:cockpit_protocol/cockpit_protocol.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_cockpit/src/world/cockpit_environment_world_transport.dart';
import 'package:flutter_cockpit/src/world/cockpit_world_asset_store.dart';
import 'package:flutter_test/flutter_test.dart';

CockpitWorld _worldWithEnvironment(CockpitWorldEnvironment env) =>
    CockpitWorld(world: 'env-test', environment: env);

// Keep Flutter >=3.32.0 compatibility while asserting effective TickerMode.
// ignore: deprecated_member_use
bool _effectiveTickerMode(BuildContext context) => TickerMode.of(context);

void main() {
  final assets = CockpitWorldAssetStore();

  group('parseCockpitBcp47Locale', () {
    test('parses language, script, and region subtags', () {
      final langOnly = parseCockpitBcp47Locale('zh');
      expect(langOnly.languageCode, 'zh');
      expect(langOnly.scriptCode, isNull);
      expect(langOnly.countryCode, isNull);

      final langRegion = parseCockpitBcp47Locale('zh-cn');
      expect(langRegion.languageCode, 'zh');
      expect(langRegion.scriptCode, isNull);
      expect(langRegion.countryCode, 'CN');

      final langScript = parseCockpitBcp47Locale('zh_hans');
      expect(langScript.languageCode, 'zh');
      expect(langScript.scriptCode, 'Hans');
      expect(langScript.countryCode, isNull);

      final full = parseCockpitBcp47Locale('zh_Hans_CN');
      expect(full.languageCode, 'zh');
      expect(full.scriptCode, 'Hans');
      expect(full.countryCode, 'CN');
      expect(full.toLanguageTag(), 'zh-Hans-CN');

      final numericRegion = parseCockpitBcp47Locale('es-419');
      expect(numericRegion.languageCode, 'es');
      expect(numericRegion.countryCode, '419');
    });

    test('rejects invalid locale tags', () {
      expect(() => parseCockpitBcp47Locale('invalid'), throwsFormatException);
      expect(() => parseCockpitBcp47Locale('123'), throwsFormatException);
      expect(
        () => parseCockpitBcp47Locale('zh_TOO_LONG_CN'),
        throwsFormatException,
      );
    });
  });

  group('CockpitEnvironmentOverride.applyToMediaQuery', () {
    test(
      'applies viewport, textScale, safeArea, brightness, and a11y flags',
      () {
        final override = CockpitEnvironmentOverride.fromProtocol(
          CockpitWorldEnvironment(
            viewport: CockpitWorldViewport(
              width: 390,
              height: 844,
              devicePixelRatio: 3.0,
            ),
            brightness: 'dark',
            textScale: 1.5,
            safeArea: CockpitWorldSafeArea(
              top: 47,
              bottom: 34,
              left: 4,
              right: 8,
            ),
            disableAnimations: true,
            boldText: true,
            highContrast: true,
            accessibleNavigation: true,
            alwaysUse24HourFormat: true,
          ),
        );
        const base = MediaQueryData(
          size: Size(800, 600),
          devicePixelRatio: 2.0,
          viewInsets: EdgeInsets.only(bottom: 240),
        );

        final applied = override.applyToMediaQuery(base);

        expect(applied.size, const Size(390, 844));
        expect(applied.devicePixelRatio, 3.0);
        expect(applied.textScaler, const TextScaler.linear(1.5));
        expect(applied.padding, const EdgeInsets.fromLTRB(4, 47, 8, 34));
        expect(applied.viewPadding, const EdgeInsets.fromLTRB(4, 47, 8, 34));
        expect(applied.viewInsets, const EdgeInsets.only(bottom: 240));
        expect(applied.platformBrightness, Brightness.dark);
        expect(applied.disableAnimations, isTrue);
        expect(applied.boldText, isTrue);
        expect(applied.highContrast, isTrue);
        expect(applied.accessibleNavigation, isTrue);
        expect(applied.alwaysUse24HourFormat, isTrue);
      },
    );
  });

  group('CockpitEnvironmentWorldTransport', () {
    late TargetPlatform? originalPlatform;
    late bool originalCursor;

    setUp(() {
      originalPlatform = debugDefaultTargetPlatformOverride;
      originalCursor = EditableText.debugDeterministicCursor;
    });

    tearDown(() {
      debugDefaultTargetPlatformOverride = originalPlatform;
      EditableText.debugDeterministicCursor = originalCursor;
    });

    test(
      'saves and restores exact initial platform and cursor overrides',
      () async {
        debugDefaultTargetPlatformOverride = TargetPlatform.linux;
        EditableText.debugDeterministicCursor = false;

        final transport = CockpitEnvironmentWorldTransport();
        addTearDown(transport.dispose);

        await transport.apply(
          _worldWithEnvironment(
            CockpitWorldEnvironment(platform: 'iOS', deterministicCursor: true),
          ),
          assets,
        );
        expect(debugDefaultTargetPlatformOverride, TargetPlatform.iOS);
        expect(EditableText.debugDeterministicCursor, isTrue);

        // Updating to another override must not lose the original saved values.
        await transport.apply(
          _worldWithEnvironment(
            CockpitWorldEnvironment(
              platform: 'android',
              deterministicCursor: false,
            ),
          ),
          assets,
        );
        expect(debugDefaultTargetPlatformOverride, TargetPlatform.android);
        expect(EditableText.debugDeterministicCursor, isFalse);

        // Clearing restores exact pre-existing initial values.
        await transport.apply(null, assets);
        expect(debugDefaultTargetPlatformOverride, TargetPlatform.linux);
        expect(EditableText.debugDeterministicCursor, isFalse);
        expect(transport.current.isEmpty, isTrue);
      },
    );

    test(
      'omitting platform/cursor in a subsequent world restores originals',
      () async {
        debugDefaultTargetPlatformOverride = null;
        EditableText.debugDeterministicCursor = true;

        final transport = CockpitEnvironmentWorldTransport();
        addTearDown(transport.dispose);

        await transport.apply(
          _worldWithEnvironment(
            CockpitWorldEnvironment(
              platform: 'macOS',
              deterministicCursor: false,
            ),
          ),
          assets,
        );
        expect(debugDefaultTargetPlatformOverride, TargetPlatform.macOS);
        expect(EditableText.debugDeterministicCursor, isFalse);

        await transport.apply(
          _worldWithEnvironment(CockpitWorldEnvironment(textScale: 1.2)),
          assets,
        );
        expect(debugDefaultTargetPlatformOverride, isNull);
        expect(EditableText.debugDeterministicCursor, isTrue);
      },
    );

    test('freezes UTC clock when set and falls back to real clock', () async {
      final transport = CockpitEnvironmentWorldTransport();
      addTearDown(transport.dispose);

      final frozen = DateTime.utc(2026, 6, 1, 9, 41);
      await transport.apply(
        _worldWithEnvironment(CockpitWorldEnvironment(clock: frozen)),
        assets,
      );
      expect(transport.nowUtc(), frozen);
      expect(transport.now(), frozen);
      expect(transport.now().isUtc, isTrue);

      final before = DateTime.now().toUtc();
      await transport.apply(null, assets);
      final live = transport.nowUtc();
      final after = DateTime.now().toUtc();
      expect(live.isUtc, isTrue);
      expect(live.isBefore(before), isFalse);
      expect(live.isAfter(after), isFalse);
    });

    test(
      'reports unappliedEnvironmentFields honestly and supports binding/fallback',
      () async {
        final fallbackCalls = <(String, Map<String, Object?>)>[];
        final transport = CockpitEnvironmentWorldTransport(
          onFallbackAction: (name, args) async {
            fallbackCalls.add((name, args));
            return name == 'setThemeMode';
          },
        );
        addTearDown(transport.dispose);

        await transport.apply(
          _worldWithEnvironment(
            CockpitWorldEnvironment(brightness: 'dark', locale: 'zh_Hans_CN'),
          ),
          assets,
        );
        expect(fallbackCalls.map((call) => call.$1).toList(), const <String>[
          'setThemeMode',
          'setLocale',
        ]);
        expect(fallbackCalls[0].$2, const <String, Object?>{'mode': 'dark'});
        expect(fallbackCalls[1].$2, const <String, Object?>{
          'locale': 'zh_Hans_CN',
        });
        expect(transport.unappliedEnvironmentFields, const <String>['locale']);

        // Late collaborative binding clears the diagnostic immediately.
        transport.markLocaleBound();
        expect(transport.unappliedEnvironmentFields, isEmpty);

        // Once bound, fallback actions are skipped for subsequent applies.
        fallbackCalls.clear();
        transport.markThemeModeBound();
        await transport.apply(
          _worldWithEnvironment(
            CockpitWorldEnvironment(brightness: 'light', locale: 'en_US'),
          ),
          assets,
        );
        expect(fallbackCalls, isEmpty);
        expect(transport.unappliedEnvironmentFields, isEmpty);
      },
    );

    test(
      'reports both brightness and locale when unbound without fallback',
      () async {
        final transport = CockpitEnvironmentWorldTransport();
        addTearDown(transport.dispose);

        await transport.apply(
          _worldWithEnvironment(
            CockpitWorldEnvironment(brightness: 'dark', locale: 'zh_CN'),
          ),
          assets,
        );
        expect(transport.unappliedEnvironmentFields, const <String>[
          'brightness',
          'locale',
        ]);
      },
    );

    test('invokes onViewportChange only when viewport changes', () async {
      final changes = <CockpitWorldViewport?>[];
      final transport = CockpitEnvironmentWorldTransport(
        onViewportChange: (viewport) async {
          changes.add(viewport);
          return true;
        },
      );
      addTearDown(transport.dispose);

      final vp = CockpitWorldViewport(width: 390, height: 844);
      await transport.apply(
        _worldWithEnvironment(CockpitWorldEnvironment(viewport: vp)),
        assets,
      );
      await transport.apply(
        _worldWithEnvironment(
          CockpitWorldEnvironment(viewport: vp, textScale: 1.3),
        ),
        assets,
      );
      await transport.apply(null, assets);

      expect(changes, <CockpitWorldViewport?>[vp, null]);
    });

    testWidgets(
      'CockpitEnvironmentScope applies MediaQuery and capture-only TickerMode without remounting',
      (tester) async {
        final transport = CockpitEnvironmentWorldTransport();
        addTearDown(transport.dispose);

        final probeKey = GlobalKey<_AnimationProbeState>();
        MediaQueryData? observedMediaQuery;
        bool? observedTickerMode;

        await tester.pumpWidget(
          MediaQuery(
            data: const MediaQueryData(size: Size(800, 600)),
            child: CockpitEnvironmentScope(
              transport: transport,
              child: Builder(
                builder: (context) {
                  observedMediaQuery = MediaQuery.of(context);
                  observedTickerMode = _effectiveTickerMode(context);
                  return _AnimationProbe(key: probeKey);
                },
              ),
            ),
          ),
        );

        final initialState = probeKey.currentState!;
        initialState.mountCount += 1;
        expect(observedTickerMode, isTrue);

        // Apply environment with freezeAnimationsOnCapture: true.
        // Outside capture window, tickers MUST remain active.
        await transport.apply(
          _worldWithEnvironment(
            CockpitWorldEnvironment(
              brightness: 'dark',
              textScale: 1.4,
              safeArea: CockpitWorldSafeArea(top: 24, bottom: 16),
              disableAnimations: true,
              boldText: true,
              freezeAnimationsOnCapture: true,
            ),
          ),
          assets,
        );
        await tester.pump();

        expect(probeKey.currentState, same(initialState));
        expect(observedMediaQuery!.platformBrightness, Brightness.dark);
        expect(observedMediaQuery!.textScaler, const TextScaler.linear(1.4));
        expect(
          observedMediaQuery!.padding,
          const EdgeInsets.only(top: 24, bottom: 16),
        );
        expect(observedMediaQuery!.disableAnimations, isTrue);
        expect(observedMediaQuery!.boldText, isTrue);
        expect(observedTickerMode, isTrue);

        final beforeTicks = initialState.controller.value;
        await tester.pump(const Duration(milliseconds: 100));
        await tester.pump(const Duration(milliseconds: 100));
        expect(initialState.controller.value, greaterThan(beforeTicks));

        // Capture window freezes TickerMode temporarily without remounting.
        await transport.runWithCaptureFreeze(() async {
          await tester.pump();
          expect(_effectiveTickerMode(probeKey.currentContext!), isFalse);
          expect(probeKey.currentState, same(initialState));

          // Nested capture keeps tickers frozen until outermost completes.
          await transport.runWithCaptureFreeze(() async {
            await tester.pump();
            expect(_effectiveTickerMode(probeKey.currentContext!), isFalse);
          });

          await tester.pump();
          expect(_effectiveTickerMode(probeKey.currentContext!), isFalse);
        });

        await tester.pump();
        expect(_effectiveTickerMode(probeKey.currentContext!), isTrue);

        // Exception inside capture window still restores TickerMode.
        var caughtCaptureError = false;
        try {
          await transport.runWithCaptureFreeze(() async {
            await tester.pump();
            expect(_effectiveTickerMode(probeKey.currentContext!), isFalse);
            throw StateError('capture failed');
          });
        } on StateError catch (error) {
          expect(error.message, 'capture failed');
          caughtCaptureError = true;
        }
        expect(caughtCaptureError, isTrue);
        await tester.pump();
        expect(_effectiveTickerMode(probeKey.currentContext!), isTrue);

        // Clearing mid-capture unfreezes immediately without corrupting depth.
        await transport.runWithCaptureFreeze(() async {
          await tester.pump();
          expect(_effectiveTickerMode(probeKey.currentContext!), isFalse);
          await transport.apply(null, assets);
          await tester.pump();
          expect(_effectiveTickerMode(probeKey.currentContext!), isTrue);
        });
        expect(transport.captureFreezeListenable.value, isFalse);

        // With freezeAnimationsOnCapture disabled/absent, tickers never freeze.
        await transport.apply(
          _worldWithEnvironment(
            CockpitWorldEnvironment(freezeAnimationsOnCapture: false),
          ),
          assets,
        );
        await transport.runWithCaptureFreeze(() async {
          await tester.pump();
          expect(_effectiveTickerMode(probeKey.currentContext!), isTrue);
        });

        // dispose() leaves listenable readable and resets state cleanly.
        await transport.dispose();
        expect(transport.current.isEmpty, isTrue);
        expect(transport.captureFreezeListenable.value, isFalse);
      },
    );

    testWidgets(
      'CockpitEnvironmentScope clips logical viewport when native resize is unavailable',
      (tester) async {
        final transport = CockpitEnvironmentWorldTransport(
          onViewportChange: (_) async => false,
        );
        addTearDown(transport.dispose);

        await tester.pumpWidget(
          MediaQuery(
            data: const MediaQueryData(size: Size(800, 600)),
            child: CockpitEnvironmentScope(
              transport: transport,
              child: const SizedBox.expand(
                key: ValueKey<String>('viewport-child'),
              ),
            ),
          ),
        );

        expect(
          tester.getSize(find.byKey(const ValueKey<String>('viewport-child'))),
          const Size(800, 600),
        );
        expect(find.byType(ClipRect), findsNothing);

        await transport.apply(
          _worldWithEnvironment(
            CockpitWorldEnvironment(
              viewport: CockpitWorldViewport(width: 390, height: 500),
            ),
          ),
          assets,
        );
        await tester.pump();

        expect(transport.nativeViewportApplied, isFalse);
        expect(find.byType(ClipRect), findsOneWidget);
        expect(
          tester.getSize(find.byKey(const ValueKey<String>('viewport-child'))),
          const Size(390, 500),
        );
        expect(
          MediaQuery.of(
            tester.element(
              find.byKey(const ValueKey<String>('viewport-child')),
            ),
          ).size,
          const Size(390, 500),
        );

        await transport.apply(null, assets);
        await tester.pump();
        expect(find.byType(ClipRect), findsNothing);
      },
    );

    test('dispose clears an applied native viewport override', () async {
      final calls = <CockpitWorldViewport?>[];
      final transport = CockpitEnvironmentWorldTransport(
        onViewportChange: (viewport) async {
          calls.add(viewport);
          return viewport != null;
        },
      );
      final viewport = CockpitWorldViewport(
        width: 390,
        height: 844,
        devicePixelRatio: 3.0,
      );

      await transport.apply(
        _worldWithEnvironment(CockpitWorldEnvironment(viewport: viewport)),
        assets,
      );
      expect(calls, <CockpitWorldViewport?>[viewport]);

      await transport.dispose();
      expect(calls, <CockpitWorldViewport?>[viewport, null]);
    });

    test(
      'reverts fallback setThemeMode and setLocale on omit, clear, and dispose',
      () async {
        final calls = <(String, Map<String, Object?>)>[];
        final transport = CockpitEnvironmentWorldTransport(
          onFallbackAction: (name, args) async {
            calls.add((name, args));
            return true;
          },
        );

        await transport.apply(
          _worldWithEnvironment(
            CockpitWorldEnvironment(brightness: 'dark', locale: 'zh_Hans_CN'),
          ),
          assets,
        );
        expect(
          calls.map((c) => (c.$1, c.$2['mode'], c.$2['locale'])).toList(),
          <(String, Object?, Object?)>[
            ('setThemeMode', 'dark', null),
            ('setLocale', null, 'zh_Hans_CN'),
          ],
        );

        // Omitting locale in the next world reverts locale only.
        calls.clear();
        await transport.apply(
          _worldWithEnvironment(CockpitWorldEnvironment(brightness: 'light')),
          assets,
        );
        expect(
          calls.map((c) => (c.$1, c.$2['mode'], c.$2['locale'])).toList(),
          <(String, Object?, Object?)>[
            ('setThemeMode', 'light', null),
            ('setLocale', null, null),
          ],
        );

        // Clearing reverts remaining themeMode fallback.
        calls.clear();
        await transport.apply(null, assets);
        expect(
          calls.map((c) => (c.$1, c.$2['mode'], c.$2['locale'])).toList(),
          <(String, Object?, Object?)>[('setThemeMode', 'system', null)],
        );

        // Clearing again does not fire redundant reverts.
        calls.clear();
        await transport.apply(null, assets);
        expect(calls, isEmpty);

        // dispose() reverts any active fallback overrides.
        await transport.apply(
          _worldWithEnvironment(
            CockpitWorldEnvironment(brightness: 'dark', locale: 'en_US'),
          ),
          assets,
        );
        calls.clear();
        await transport.dispose();
        expect(
          calls.map((c) => (c.$1, c.$2['mode'], c.$2['locale'])).toList(),
          <(String, Object?, Object?)>[
            ('setThemeMode', 'system', null),
            ('setLocale', null, null),
          ],
        );

        // Bound fields are not reverted via fallback.
        final boundCalls = <(String, Map<String, Object?>)>[];
        final boundTransport = CockpitEnvironmentWorldTransport(
          onFallbackAction: (name, args) async {
            boundCalls.add((name, args));
            return true;
          },
        );
        await boundTransport.apply(
          _worldWithEnvironment(
            CockpitWorldEnvironment(brightness: 'dark', locale: 'fr_FR'),
          ),
          assets,
        );
        boundTransport
          ..markThemeModeBound()
          ..markLocaleBound();
        boundCalls.clear();
        await boundTransport.apply(null, assets);
        expect(boundCalls, isEmpty);
        await boundTransport.dispose();
      },
    );
  });
}

class _AnimationProbe extends StatefulWidget {
  const _AnimationProbe({super.key});

  @override
  State<_AnimationProbe> createState() => _AnimationProbeState();
}

class _AnimationProbeState extends State<_AnimationProbe>
    with SingleTickerProviderStateMixin {
  late final AnimationController controller = AnimationController(
    vsync: this,
    duration: const Duration(seconds: 2),
  )..repeat();

  int mountCount = 0;

  @override
  void dispose() {
    controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return const SizedBox.shrink();
  }
}
