import 'dart:convert';

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_cockpit/flutter_cockpit_flutter.dart';
import 'package:flutter_cockpit/src/executor/cockpit_execution_cancellation_token.dart';
import 'package:flutter_cockpit/src/runtime/cockpit_runtime_tree_visibility.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('CockpitTargetGeometryResolver transforms', () {
    testWidgets('accounts for Transform.scale and Transform.rotate', (
      tester,
    ) async {
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: Center(
            child: Transform.scale(
              scale: 2,
              child: const SizedBox(
                key: ValueKey<String>('scaled-box'),
                width: 50,
                height: 40,
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      final scaledElement = tester.element(
        find.byKey(const ValueKey<String>('scaled-box')),
      );
      final scaledGeometry = CockpitTargetGeometryResolver.maybeFromElement(
        scaledElement,
      );
      expect(scaledGeometry, isNotNull);
      expect(scaledGeometry!.width, closeTo(100, 0.01));
      expect(scaledGeometry.height, closeTo(80, 0.01));

      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: Center(
            child: Transform.rotate(
              angle: 1.5707963267948966, // 90 degrees
              child: const SizedBox(
                key: ValueKey<String>('rotated-box'),
                width: 100,
                height: 40,
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      final rotatedElement = tester.element(
        find.byKey(const ValueKey<String>('rotated-box')),
      );
      final rotatedGeometry = CockpitTargetGeometryResolver.maybeFromElement(
        rotatedElement,
      );
      expect(rotatedGeometry, isNotNull);
      expect(rotatedGeometry!.width, closeTo(40, 0.1));
      expect(rotatedGeometry.height, closeTo(100, 0.1));
    });

    testWidgets('accounts for InteractiveViewer transform', (tester) async {
      final controller = TransformationController(
        Matrix4.identity()..scaleByDouble(1.5, 1.5, 1, 1),
      );
      addTearDown(controller.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 300,
              height: 300,
              child: InteractiveViewer(
                transformationController: controller,
                child: const Align(
                  alignment: Alignment.topLeft,
                  child: SizedBox(
                    key: ValueKey<String>('viewer-box'),
                    width: 60,
                    height: 30,
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      final geometry = CockpitTargetGeometryResolver.maybeFromElement(
        tester.element(find.byKey(const ValueKey<String>('viewer-box'))),
      );
      expect(geometry, isNotNull);
      expect(geometry!.width, closeTo(90, 0.1));
      expect(geometry.height, closeTo(45, 0.1));
    });
  });

  group('CockpitSurface scroll and target node fixes', () {
    testWidgets(
      'registered scrollable still uses gesture scrolling when not programmatic',
      (tester) async {
        final registry = CockpitTargetRegistry(routeName: '/list');
        final controller = ScrollController();
        addTearDown(controller.dispose);

        await tester.pumpWidget(
          MaterialApp(
            home: CockpitSurface(
              routeName: '/list',
              registry: registry,
              gestureDelay: tester.pump,
              child: Scaffold(
                body: SizedBox(
                  height: 300,
                  child: ListView.builder(
                    key: const ValueKey<String>('registered-list'),
                    controller: controller,
                    itemExtent: 60,
                    itemCount: 30,
                    itemBuilder: (context, index) => Text('Row $index'),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final surfaceState = tester.state<CockpitSurfaceState>(
          find.byType(CockpitSurface),
        );
        // Force the scrollable to be discovered and registered.
        final discovered = surfaceState.snapshot().visibleTargets.where(
          (target) => target.keyValue == 'registered-list',
        );
        expect(discovered, isNotEmpty);

        final result = await surfaceState.scrollByViewport(
          scrollableKey: 'registered-list',
          duration: const Duration(milliseconds: 120),
          probeDuringScroll: false,
        );

        expect(result.didScroll, isTrue);
        expect(result.strategy, 'gesture');
        expect(controller.offset, greaterThan(0));
      },
    );

    testWidgets(
      'discovers and scrolls centered CustomScrollView with negative minScrollExtent',
      (tester) async {
        final centerKey = UniqueKey();
        final controller = ScrollController();
        addTearDown(controller.dispose);

        await tester.pumpWidget(
          MaterialApp(
            home: CockpitSurface(
              routeName: '/centered',
              child: Scaffold(
                body: SizedBox(
                  height: 240,
                  child: CustomScrollView(
                    key: const ValueKey<String>('centered-scroll'),
                    controller: controller,
                    center: centerKey,
                    slivers: <Widget>[
                      SliverList.builder(
                        itemCount: 10,
                        itemBuilder: (context, index) =>
                            SizedBox(height: 80, child: Text('Before $index')),
                      ),
                      SliverList.builder(
                        key: centerKey,
                        itemCount: 1,
                        itemBuilder: (context, index) =>
                            const SizedBox(height: 240, child: Text('Anchor')),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(controller.position.minScrollExtent, lessThan(0));
        expect(controller.position.maxScrollExtent, 0);

        final surfaceState = tester.state<CockpitSurfaceState>(
          find.byType(CockpitSurface),
        );
        final result = await surfaceState.scrollByViewport(
          reverse: true,
          scrollableKey: 'centered-scroll',
          duration: Duration.zero,
        );

        expect(result.didScroll, isTrue);
        expect(controller.offset, lessThan(0));
      },
    );

    testWidgets('discovers and scrolls TwoDimensionalScrollable', (
      tester,
    ) async {
      final verticalController = ScrollController();
      final horizontalController = ScrollController();
      addTearDown(verticalController.dispose);
      addTearDown(horizontalController.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: CockpitSurface(
            routeName: '/grid2d',
            child: Scaffold(
              body: SizedBox(
                width: 200,
                height: 200,
                child: _SimpleTwoDimensionalGrid(
                  key: const ValueKey<String>('grid-2d'),
                  verticalDetails: ScrollableDetails.vertical(
                    controller: verticalController,
                  ),
                  horizontalDetails: ScrollableDetails.horizontal(
                    controller: horizontalController,
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final surfaceState = tester.state<CockpitSurfaceState>(
        find.byType(CockpitSurface),
      );
      final result = await surfaceState.scrollByViewport(
        scrollableKey: 'grid-2d',
        duration: Duration.zero,
      );

      expect(result.didScroll, isTrue);
      expect(
        verticalController.offset > 0 || horizontalController.offset > 0,
        isTrue,
      );
    });

    testWidgets('scrollByViewport rejects pre-cancelled token', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: CockpitSurface(
            routeName: '/cancel-scroll',
            child: Scaffold(
              body: ListView.builder(
                itemCount: 30,
                itemBuilder: (context, index) => Text('Item $index'),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final surfaceState = tester.state<CockpitSurfaceState>(
        find.byType(CockpitSurface),
      );
      final token = CockpitExecutionCancellationToken()..cancel('stop');
      await expectLater(
        surfaceState.scrollByViewport(cancellationToken: token),
        throwsA(isA<CockpitExecutionCancelledException>()),
      );
    });

    testWidgets(
      'CockpitTargetNode unregisters old registry and old id on swap (D-12)',
      (tester) async {
        final firstRegistry = CockpitTargetRegistry(routeName: '/a');
        final secondRegistry = CockpitTargetRegistry(routeName: '/b');

        Widget buildWith({
          required CockpitTargetRegistry registry,
          required String id,
        }) {
          return Directionality(
            textDirection: TextDirection.ltr,
            child: CockpitSurface(
              key: ObjectKey(registry),
              routeName: registry.routeName ?? '/',
              registry: registry,
              child: CockpitTargetNode(
                key: const GlobalObjectKey('reparented-node'),
                registrationId: id,
                text: 'Node',
                child: const SizedBox(width: 40, height: 40),
              ),
            ),
          );
        }

        await tester.pumpWidget(buildWith(registry: firstRegistry, id: 'id-1'));
        expect(
          firstRegistry.registeredTargets.map((t) => t.registrationId),
          <String>['id-1'],
        );

        await tester.pumpWidget(
          buildWith(registry: secondRegistry, id: 'id-2'),
        );
        expect(firstRegistry.registeredTargets, isEmpty);
        expect(
          secondRegistry.registeredTargets.map((t) => t.registrationId),
          <String>['id-2'],
        );

        await tester.pumpWidget(
          buildWith(registry: secondRegistry, id: 'id-3'),
        );
        expect(
          secondRegistry.registeredTargets.map((t) => t.registrationId),
          <String>['id-3'],
        );
      },
    );
  });

  group('Key events, clipboard, grapheme eraseText, obscureText, and app state', () {
    test(
      'CockpitKeyEventRequest rejects non-String character with FormatException',
      () {
        expect(
          () => CockpitKeyEventRequest.fromJson(const <String, Object?>{
            'logicalKey': 'enter',
            'character': 42,
          }),
          throwsA(isA<FormatException>()),
        );
      },
    );

    testWidgets(
      'key events use real USB HID physical keys, omit control chars, and tolerate duplicate press/release',
      (tester) async {
        final registry = CockpitTargetRegistry(routeName: '/keys');
        final captured = <KeyEvent>[];
        final focusNode = FocusNode();
        addTearDown(focusNode.dispose);

        await tester.pumpWidget(
          MaterialApp(
            home: CockpitSurface(
              routeName: '/keys',
              registry: registry,
              child: Focus(
                focusNode: focusNode,
                autofocus: true,
                onKeyEvent: (node, event) {
                  captured.add(event);
                  return KeyEventResult.handled;
                },
                child: const SizedBox(width: 80, height: 80),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final executor = InAppCockpitCommandExecutor(
          registry: registry,
          postActionSettler: () async => tester.pump(),
        );

        final escapeResult = await executor.execute(
          CockpitCommand(
            commandId: 'esc',
            commandType: CockpitCommandType.sendKeyEvent,
            parameters: const <String, Object?>{'logicalKey': 'escape'},
          ),
        );
        expect(escapeResult.success, isTrue);
        final escapeDown = captured.whereType<KeyDownEvent>().first;
        expect(escapeDown.physicalKey, PhysicalKeyboardKey.escape);
        expect(escapeDown.character, isNull);

        // Duplicate keyDown and stray keyUp must not trigger HardwareKeyboard assertions.
        final down1 = await executor.execute(
          CockpitCommand(
            commandId: 'down-1',
            commandType: CockpitCommandType.sendKeyDownEvent,
            parameters: const <String, Object?>{'logicalKey': 'keyA'},
          ),
        );
        final down2 = await executor.execute(
          CockpitCommand(
            commandId: 'down-2',
            commandType: CockpitCommandType.sendKeyDownEvent,
            parameters: const <String, Object?>{'logicalKey': 'keyA'},
          ),
        );
        final up1 = await executor.execute(
          CockpitCommand(
            commandId: 'up-1',
            commandType: CockpitCommandType.sendKeyUpEvent,
            parameters: const <String, Object?>{'logicalKey': 'keyA'},
          ),
        );
        final up2 = await executor.execute(
          CockpitCommand(
            commandId: 'up-2',
            commandType: CockpitCommandType.sendKeyUpEvent,
            parameters: const <String, Object?>{'logicalKey': 'keyA'},
          ),
        );
        expect(down1.success, isTrue);
        expect(down2.success, isTrue);
        expect(up1.success, isTrue);
        expect(up2.success, isTrue);
      },
    );

    testWidgets('Shift+Enter is not intercepted as textInputAction', (
      tester,
    ) async {
      final registry = CockpitTargetRegistry(routeName: '/shift-enter');
      var submitted = false;
      var sawEnterKey = false;
      final controller = TextEditingController();
      addTearDown(controller.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: CockpitSurface(
            routeName: '/shift-enter',
            registry: registry,
            child: Scaffold(
              body: Focus(
                onKeyEvent: (node, event) {
                  if (event is KeyDownEvent &&
                      event.logicalKey == LogicalKeyboardKey.enter) {
                    sawEnterKey = true;
                    return KeyEventResult.handled;
                  }
                  return KeyEventResult.ignored;
                },
                child: TextField(
                  key: const ValueKey<String>('single-line'),
                  controller: controller,
                  autofocus: true,
                  textInputAction: TextInputAction.send,
                  onSubmitted: (_) => submitted = true,
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final executor = InAppCockpitCommandExecutor(
        registry: registry,
        postActionSettler: () async => tester.pump(),
      );

      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      addTearDown(() => tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft));

      final result = await executor.execute(
        CockpitCommand(
          commandId: 'shift-enter-cmd',
          commandType: CockpitCommandType.sendKeyEvent,
          parameters: const <String, Object?>{'logicalKey': 'enter'},
        ),
      );

      expect(result.success, isTrue);
      expect(submitted, isFalse);
      expect(sawEnterKey, isTrue);
    });

    testWidgets('eraseText removes grapheme clusters without lone surrogates', (
      tester,
    ) async {
      final registry = CockpitTargetRegistry(routeName: '/emoji');
      final controller = TextEditingController(text: 'a😀👨‍👩‍👧‍👦e\u0301');
      addTearDown(controller.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: CockpitSurface(
            routeName: '/emoji',
            registry: registry,
            child: Scaffold(
              body: TextField(
                key: const ValueKey<String>('emoji-field'),
                controller: controller,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final executor = InAppCockpitCommandExecutor(
        registry: registry,
        postActionSettler: () async => tester.pump(),
      );

      final erase1 = await executor.execute(
        CockpitCommand(
          commandId: 'erase-1',
          commandType: CockpitCommandType.eraseText,
          locator: const CockpitLocator(key: 'emoji-field'),
          parameters: const <String, Object?>{'characters': 1},
        ),
      );
      expect(erase1.success, isTrue);
      expect(controller.text, 'a😀👨‍👩‍👧‍👦');

      final erase2 = await executor.execute(
        CockpitCommand(
          commandId: 'erase-2',
          commandType: CockpitCommandType.eraseText,
          locator: const CockpitLocator(key: 'emoji-field'),
          parameters: const <String, Object?>{'characters': 1},
        ),
      );
      expect(erase2.success, isTrue);
      expect(controller.text, 'a😀');

      final erase3 = await executor.execute(
        CockpitCommand(
          commandId: 'erase-3',
          commandType: CockpitCommandType.eraseText,
          locator: const CockpitLocator(key: 'emoji-field'),
          parameters: const <String, Object?>{'characters': 1},
        ),
      );
      expect(erase3.success, isTrue);
      expect(controller.text, 'a');
    });

    testWidgets(
      'pasteText prefers updated platform clipboard and falls back when empty or unavailable',
      (tester) async {
        final registry = CockpitTargetRegistry(routeName: '/clip');
        final controller = TextEditingController(text: 'initial');
        addTearDown(controller.dispose);
        var clipboard = '';
        var failGet = false;

        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          (call) async {
            if (call.method == 'Clipboard.setData') {
              clipboard =
                  (call.arguments as Map<Object?, Object?>)['text']! as String;
              return null;
            }
            if (call.method == 'Clipboard.getData') {
              if (failGet) {
                throw PlatformException(code: 'unavailable');
              }
              return <String, Object?>{'text': clipboard};
            }
            return null;
          },
        );
        addTearDown(
          () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
            SystemChannels.platform,
            null,
          ),
        );

        await tester.pumpWidget(
          MaterialApp(
            home: CockpitSurface(
              routeName: '/clip',
              registry: registry,
              child: Scaffold(
                body: TextField(
                  key: const ValueKey<String>('clip-field'),
                  controller: controller,
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final executor = InAppCockpitCommandExecutor(
          registry: registry,
          postActionSettler: () async => tester.pump(),
        );
        const locator = CockpitLocator(key: 'clip-field');

        await executor.execute(
          CockpitCommand(
            commandId: 'copy-1',
            commandType: CockpitCommandType.copyText,
            locator: locator,
          ),
        );
        // External clipboard update overrides _inAppClipboardText.
        clipboard = 'external';
        controller.clear();
        final pasteExternal = await executor.execute(
          CockpitCommand(
            commandId: 'paste-ext',
            commandType: CockpitCommandType.pasteText,
            locator: locator,
          ),
        );
        expect(pasteExternal.success, isTrue);
        expect(controller.text, 'external');

        // Empty platform clipboard falls back to _inAppClipboardText.
        clipboard = '';
        controller.clear();
        final pasteEmptyFallback = await executor.execute(
          CockpitCommand(
            commandId: 'paste-empty',
            commandType: CockpitCommandType.pasteText,
            locator: locator,
          ),
        );
        expect(pasteEmptyFallback.success, isTrue);
        expect(controller.text, 'initial');

        // Unavailable platform clipboard falls back to _inAppClipboardText.
        failGet = true;
        controller.clear();
        final pasteErrorFallback = await executor.execute(
          CockpitCommand(
            commandId: 'paste-err',
            commandType: CockpitCommandType.pasteText,
            locator: locator,
          ),
        );
        expect(pasteErrorFallback.success, isTrue);
        expect(controller.text, 'initial');
      },
    );

    testWidgets(
      'obscureText fields never leak secrets via discovery or copyText',
      (tester) async {
        final registry = CockpitTargetRegistry(routeName: '/auth');
        final materialController = TextEditingController(text: 's3cr3t-mat');
        final cupertinoController = TextEditingController(text: 's3cr3t-cup');
        final formController = TextEditingController(text: 's3cr3t-form');
        final unlabeledController = TextEditingController(text: 's3cr3t-raw');
        addTearDown(materialController.dispose);
        addTearDown(cupertinoController.dispose);
        addTearDown(formController.dispose);
        addTearDown(unlabeledController.dispose);

        var clipboardWrites = 0;
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          (call) async {
            if (call.method == 'Clipboard.setData') {
              clipboardWrites += 1;
            }
            return null;
          },
        );
        addTearDown(
          () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
            SystemChannels.platform,
            null,
          ),
        );

        await tester.pumpWidget(
          MaterialApp(
            home: CockpitSurface(
              routeName: '/auth',
              registry: registry,
              child: Scaffold(
                body: Column(
                  children: <Widget>[
                    TextField(
                      key: const ValueKey<String>('pw-mat'),
                      controller: materialController,
                      obscureText: true,
                      decoration: const InputDecoration(labelText: 'Password'),
                    ),
                    CupertinoTextField(
                      key: const ValueKey<String>('pw-cup'),
                      controller: cupertinoController,
                      obscureText: true,
                      placeholder: 'PIN',
                    ),
                    TextFormField(
                      key: const ValueKey<String>('pw-form'),
                      controller: formController,
                      obscureText: true,
                    ),
                    TextField(
                      key: const ValueKey<String>('pw-raw'),
                      controller: unlabeledController,
                      obscureText: true,
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final snapshot = tester
            .state<CockpitSurfaceState>(find.byType(CockpitSurface))
            .snapshot();
        final encoded = jsonEncode(snapshot.toJson());
        expect(encoded, isNot(contains('s3cr3t-mat')));
        expect(encoded, isNot(contains('s3cr3t-cup')));
        expect(encoded, isNot(contains('s3cr3t-form')));
        expect(encoded, isNot(contains('s3cr3t-raw')));

        final executor = InAppCockpitCommandExecutor(
          registry: registry,
          postActionSettler: () async => tester.pump(),
        );
        final copyResult = await executor.execute(
          CockpitCommand(
            commandId: 'copy-secret',
            commandType: CockpitCommandType.copyText,
            locator: const CockpitLocator(key: 'pw-mat'),
          ),
        );
        expect(copyResult.success, isFalse);
        expect(clipboardWrites, 0);
      },
    );

    test(
      'describeApp handles non-finite doubles and charges primitive-heavy collections',
      () async {
        final nonFiniteExecutor = InAppCockpitCommandExecutor(
          registry: CockpitTargetRegistry(routeName: '/state'),
          appStateProvider: () => <String, Object?>{
            'nan': double.nan,
            'inf': double.infinity,
            'negInf': double.negativeInfinity,
          },
        );
        final ok = await nonFiniteExecutor.execute(
          CockpitCommand(
            commandId: 'describe-nonfinite',
            commandType: CockpitCommandType.describeApp,
          ),
        );
        expect(ok.success, isTrue);
        expect(() => jsonEncode(ok.toJson()), returnsNormally);
        expect(ok.appState, <String, Object?>{
          'nan': 'NaN',
          'inf': 'Infinity',
          'negInf': '-Infinity',
        });

        final hugeListExecutor = InAppCockpitCommandExecutor(
          registry: CockpitTargetRegistry(routeName: '/state'),
          appStateProvider: () => <String, Object?>{
            'nums': List<int>.filled(35000, 1),
          },
        );
        final rejected = await hugeListExecutor.execute(
          CockpitCommand(
            commandId: 'describe-huge',
            commandType: CockpitCommandType.describeApp,
          ),
        );
        expect(rejected.success, isFalse);
      },
    );
  });

  group('Text input handler and opaque OverlayEntry visibility', () {
    testWidgets(
      'honors clearExisting: false and skips value updates for focusTextInput',
      (tester) async {
        final controller = TextEditingController(text: 'Hello');
        addTearDown(controller.dispose);
        var valueUpdates = 0;
        controller.addListener(() => valueUpdates += 1);
        final registry = CockpitTargetRegistry(routeName: '/text-handler');

        await tester.pumpWidget(
          MaterialApp(
            home: CockpitSurface(
              routeName: '/text-handler',
              registry: registry,
              child: Scaffold(
                body: TextField(
                  key: const ValueKey<String>('editor'),
                  controller: controller,
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final target = registry.visibleTargets.firstWhere(
          (item) => item.keyValue == 'editor',
        );
        target.onTextInput!(const CockpitTextInputRequest(requestFocus: true));
        expect(valueUpdates, 0);

        controller.selection = const TextSelection.collapsed(offset: 5);
        final updatesAfterSelection = valueUpdates;
        target.onTextInput!(
          const CockpitTextInputRequest(text: ' World', clearExisting: false),
        );
        expect(controller.text, 'Hello World');
        expect(valueUpdates, greaterThan(updatesAfterSelection));

        target.onTextInput!(
          const CockpitTextInputRequest(text: 'Replaced', clearExisting: true),
        );
        expect(controller.text, 'Replaced');

        // Unmounting the field makes the retained closure a safe no-op.
        await tester.pumpWidget(const SizedBox.shrink());
        expect(
          () => target.onTextInput!(
            const CockpitTextInputRequest(text: 'After dispose'),
          ),
          returnsNormally,
        );
      },
    );

    testWidgets('detects non-ModalRoute opaque OverlayEntry occlusion', (
      tester,
    ) async {
      final bgKey = GlobalKey();
      final fgKey = GlobalKey();

      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: CockpitSurface(
            routeName: '/overlay',
            child: Overlay(
              initialEntries: <OverlayEntry>[
                OverlayEntry(
                  maintainState: true,
                  builder: (_) => SizedBox(
                    key: bgKey,
                    width: 100,
                    height: 100,
                    child: const Text('Hidden behind opaque overlay'),
                  ),
                ),
                OverlayEntry(
                  opaque: true,
                  builder: (_) => SizedBox(
                    key: fgKey,
                    width: 100,
                    height: 100,
                    child: const Text('Top opaque overlay'),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pump();

      expect(
        cockpitIsVisibleInRuntimeTree(bgKey.currentContext! as Element),
        isFalse,
      );
      expect(
        cockpitIsVisibleInRuntimeTree(fgKey.currentContext! as Element),
        isTrue,
      );

      final surfaceState = tester.state<CockpitSurfaceState>(
        find.byType(CockpitSurface),
      );
      final visibleTexts = surfaceState
          .snapshot()
          .visibleTargets
          .where((target) => !target.coveredByOverlay)
          .map((target) => target.text)
          .toList();
      expect(visibleTexts, contains('Top opaque overlay'));
      expect(visibleTexts, isNot(contains('Hidden behind opaque overlay')));
    });

    testWidgets(
      'deduplicates many targets with duplicate signals accurately (D-8)',
      (tester) async {
        await tester.pumpWidget(
          MaterialApp(
            home: CockpitSurface(
              routeName: '/dedup',
              child: Scaffold(
                body: Wrap(
                  children: List<Widget>.generate(
                    40,
                    (index) => Text('Duplicate $index'),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final targets = tester
            .state<CockpitSurfaceState>(find.byType(CockpitSurface))
            .snapshot(options: const CockpitSnapshotOptions(maxTargets: 100))
            .visibleTargets;
        for (var i = 0; i < 40; i += 1) {
          expect(
            targets.where((target) => target.text == 'Duplicate $i'),
            hasLength(1),
          );
        }
      },
    );
  });
}

class _SimpleTwoDimensionalGrid extends TwoDimensionalScrollView {
  _SimpleTwoDimensionalGrid({
    super.key,
    super.verticalDetails,
    super.horizontalDetails,
  }) : super(delegate: _GridDelegate());

  @override
  Widget buildViewport(
    BuildContext context,
    ViewportOffset verticalOffset,
    ViewportOffset horizontalOffset,
  ) {
    return _SimpleTwoDimensionalViewport(
      verticalOffset: verticalOffset,
      verticalAxisDirection: verticalDetails.direction,
      horizontalOffset: horizontalOffset,
      horizontalAxisDirection: horizontalDetails.direction,
      mainAxis: mainAxis,
      delegate: delegate as TwoDimensionalChildBuilderDelegate,
      clipBehavior: clipBehavior,
    );
  }
}

class _GridDelegate extends TwoDimensionalChildBuilderDelegate {
  _GridDelegate() : super(builder: _buildCell);

  static Widget? _buildCell(BuildContext context, ChildVicinity vicinity) {
    if (vicinity.xIndex < 0 ||
        vicinity.yIndex < 0 ||
        vicinity.xIndex >= 10 ||
        vicinity.yIndex >= 10) {
      return null;
    }
    return SizedBox(
      width: 100,
      height: 100,
      child: Text('Cell ${vicinity.xIndex},${vicinity.yIndex}'),
    );
  }
}

class _SimpleTwoDimensionalViewport extends TwoDimensionalViewport {
  const _SimpleTwoDimensionalViewport({
    required super.verticalOffset,
    required super.verticalAxisDirection,
    required super.horizontalOffset,
    required super.horizontalAxisDirection,
    required super.mainAxis,
    required super.delegate,
    super.clipBehavior,
  });

  @override
  RenderTwoDimensionalViewport createRenderObject(BuildContext context) {
    return _RenderSimpleTwoDimensionalViewport(
      horizontalOffset: horizontalOffset,
      horizontalAxisDirection: horizontalAxisDirection,
      verticalOffset: verticalOffset,
      verticalAxisDirection: verticalAxisDirection,
      mainAxis: mainAxis,
      delegate: delegate,
      childManager: context as TwoDimensionalChildManager,
      clipBehavior: clipBehavior,
    );
  }
}

class _RenderSimpleTwoDimensionalViewport extends RenderTwoDimensionalViewport {
  _RenderSimpleTwoDimensionalViewport({
    required super.horizontalOffset,
    required super.horizontalAxisDirection,
    required super.verticalOffset,
    required super.verticalAxisDirection,
    required super.mainAxis,
    required super.delegate,
    required super.childManager,
    super.clipBehavior,
  });

  @override
  void layoutChildSequence() {
    const cellSize = 100.0;
    const count = 10;
    final total = count * cellSize;
    horizontalOffset.applyContentDimensions(
      0,
      (total - viewportDimension.width).clamp(0, double.infinity),
    );
    verticalOffset.applyContentDimensions(
      0,
      (total - viewportDimension.height).clamp(0, double.infinity),
    );
    for (var x = 0; x < count; x += 1) {
      for (var y = 0; y < count; y += 1) {
        final child = buildOrObtainChildFor(
          ChildVicinity(xIndex: x, yIndex: y),
        );
        if (child != null) {
          child.layout(
            const BoxConstraints.tightFor(width: cellSize, height: cellSize),
          );
          parentDataOf(child).layoutOffset = Offset(
            x * cellSize - horizontalOffset.pixels,
            y * cellSize - verticalOffset.pixels,
          );
        }
      }
    }
  }
}
