import 'dart:ui' as ui;

import 'package:cockpit_protocol/cockpit_protocol.dart';
import 'package:flutter/material.dart';
import 'package:flutter_cockpit/src/runtime/cockpit_style_inspector.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets(
    'extracts accurate Text, Padding, Flex.spacing, Decoration, Image, and overflow facts',
    (tester) async {
      final recorder = ui.PictureRecorder();
      final canvas = Canvas(recorder);
      canvas.drawRect(const Rect.fromLTWH(0, 0, 64, 48), Paint());
      final testImage = await recorder.endRecording().toImage(64, 48);
      addTearDown(testImage.dispose);

      const containerKey = ValueKey<String>('card');
      const flexKey = ValueKey<String>('row');
      const textKey = ValueKey<String>('title');
      const overflowKey = ValueKey<String>('overflow');
      const imageKey = ValueKey<String>('thumb');

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: Container(
                key: containerKey,
                padding: const EdgeInsets.fromLTRB(12, 8, 20, 16),
                decoration: BoxDecoration(
                  color: const Color(0xFF112233),
                  border: Border.all(color: const Color(0xFF445566), width: 2),
                  borderRadius: BorderRadius.circular(14),
                  boxShadow: const <BoxShadow>[
                    BoxShadow(
                      color: Color(0x33000000),
                      offset: Offset(0, 4),
                      blurRadius: 10,
                    ),
                  ],
                ),
                child: Column(
                  key: flexKey,
                  mainAxisSize: MainAxisSize.min,
                  spacing: 10,
                  children: <Widget>[
                    const Text(
                      'Hello Cockpit',
                      key: textKey,
                      style: TextStyle(
                        fontFamily: 'Roboto',
                        fontSize: 18,
                        fontWeight: FontWeight.w700,
                        height: 1.4,
                        letterSpacing: 0.5,
                        color: Color(0xFFABCDEF),
                      ),
                    ),
                    const SizedBox(
                      width: 60,
                      child: Text(
                        'This text is intentionally far too long to fit inside a single sixty pixel line.',
                        key: overflowKey,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    RawImage(
                      key: imageKey,
                      image: testImage,
                      width: 32,
                      height: 24,
                      fit: BoxFit.cover,
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );

      final containerNode = CockpitStyleInspector.inspectElement(
        tester.element(find.byKey(containerKey)),
      )!;
      expect(containerNode.decoration?.backgroundColor, '#FF112233');
      expect(containerNode.decoration?.borderRadius, '14');
      expect(containerNode.decoration?.border, '2 #FF445566');
      expect(
        containerNode.decoration?.boxShadow,
        '0,4 blur:10 spread:0 #33000000',
      );
      expect(
        containerNode.localPadding,
        CockpitStyleEdgeInsets(top: 10, right: 22, bottom: 18, left: 14),
      );
      expect(containerNode.textStyle, isNull);

      final flexNode = CockpitStyleInspector.inspectElement(
        tester.element(find.byKey(flexKey)),
      )!;
      expect(flexNode.flexSpacing, 10);

      final textNode = CockpitStyleInspector.inspectElement(
        tester.element(find.byKey(textKey)),
      )!;
      expect(textNode.textStyle?.textPreview, 'Hello Cockpit');
      expect(textNode.textStyle?.fontFamily, 'Roboto');
      expect(textNode.textStyle?.fontSize, 18);
      expect(textNode.textStyle?.fontWeight, 700);
      expect(textNode.textStyle?.height, 1.4);
      expect(textNode.textStyle?.letterSpacing, 0.5);
      expect(textNode.textStyle?.color, '#FFABCDEF');
      expect(textNode.textStyle?.didExceedMaxLines, isFalse);

      final overflowNode = CockpitStyleInspector.inspectElement(
        tester.element(find.byKey(overflowKey)),
      )!;
      expect(overflowNode.textStyle?.maxLines, 1);
      expect(overflowNode.textStyle?.overflow, 'ellipsis');
      expect(overflowNode.textStyle?.didExceedMaxLines, isTrue);

      final imageNode = CockpitStyleInspector.inspectElement(
        tester.element(find.byKey(imageKey)),
      )!;
      expect(imageNode.image?.logicalWidth, 32);
      expect(imageNode.image?.logicalHeight, 24);
      expect(imageNode.image?.intrinsicWidth, 64);
      expect(imageNode.image?.intrinsicHeight, 48);
      expect(imageNode.image?.fit, 'cover');

      final assertion =
          evaluateCockpitStyleExpectation(textNode, <String, Object?>{
            'fontSize': 18,
            'fontWeight': 700,
            'color': '#ffabcdef',
            'height': 1.4,
            'didExceedMaxLines': false,
          });
      expect(assertion.matched, isTrue);
    },
  );

  testWidgets('redacts obscureText fields and truncates long text previews', (
    tester,
  ) async {
    final controller = TextEditingController(text: 's3cr3t-password-1234');
    addTearDown(controller.dispose);
    final longText = 'A' * 400;

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Column(
            children: <Widget>[
              TextField(
                key: const ValueKey<String>('pwd'),
                controller: controller,
                obscureText: true,
              ),
              Text(longText, key: const ValueKey<String>('long')),
            ],
          ),
        ),
      ),
    );

    final snapshot = CockpitStyleInspector.collect(
      tester.element(find.byType(Scaffold)),
      viewportSize: const Size(800, 600),
    );
    final flattened = _flatten(snapshot.nodes);
    final joined = flattened
        .map((n) => n.textStyle?.textPreview ?? '')
        .join(' ');
    expect(joined, isNot(contains('s3cr3t-password-1234')));
    expect(
      flattened.any(
        (n) => n.textStyle?.textPreview == CockpitNetworkRedactor.masked,
      ),
      isTrue,
    );

    final longNode = flattened.firstWhere((n) => n.key == 'long');
    expect(
      longNode.textStyle?.textPreview?.length,
      cockpitStyleMaxTextPreviewLength,
    );
  });

  testWidgets('prunes offscreen, zero-size, and opacity-0 subtrees early', (
    tester,
  ) async {
    const stackKey = ValueKey<String>('prune-stack');
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Stack(
            key: stackKey,
            children: <Widget>[
              const Positioned(
                left: 10,
                top: 10,
                child: Text('visible', key: ValueKey<String>('visible')),
              ),
              const Positioned(
                left: 2000,
                top: 2000,
                child: Text('offscreen', key: ValueKey<String>('offscreen')),
              ),
              const SizedBox.shrink(
                child: Text('zerosize', key: ValueKey<String>('zerosize')),
              ),
              const Opacity(
                opacity: 0,
                child: Text('hidden', key: ValueKey<String>('hidden')),
              ),
            ],
          ),
        ),
      ),
    );

    final snapshot = CockpitStyleInspector.collect(
      tester.element(find.byKey(stackKey)),
      viewportSize: const Size(800, 600),
    );
    final nodes = _flatten(snapshot.nodes);
    final keys = nodes.map((n) => n.key).whereType<String>().toSet();
    expect(keys, contains('visible'));
    expect(keys, isNot(contains('offscreen')));
    expect(keys, isNot(contains('zerosize')));
    expect(keys, isNot(contains('hidden')));
    final visible = nodes.firstWhere((n) => n.key == 'visible');
    expect(visible.rect.x, 10);
    expect(visible.rect.y, 10);
  });

  testWidgets('respects maxNodes bound and collects 1000-node tree quickly', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Wrap(
            children: <Widget>[
              for (var i = 0; i < 1000; i += 1)
                Container(
                  width: 10,
                  height: 10,
                  color: Color(0xFF000000 | ((i * 37) & 0xFFFFFF)),
                ),
            ],
          ),
        ),
      ),
    );

    final root = tester.element(find.byType(Wrap));
    final stopwatch = Stopwatch()..start();
    final bounded = CockpitStyleInspector.collect(
      root,
      maxNodes: 150,
      viewportSize: const Size(800, 600),
    );
    stopwatch.stop();

    expect(_flatten(bounded.nodes).length, lessThanOrEqualTo(150));
    expect(bounded.truncated, isTrue);
    expect(stopwatch.elapsedMilliseconds, lessThan(200));

    final clampedHigh = CockpitStyleInspector.collect(
      root,
      maxNodes: 9999,
      viewportSize: const Size(800, 600),
    );
    expect(_flatten(clampedHigh.nodes).length, lessThanOrEqualTo(500));
    expect(clampedHigh.truncated, isTrue);
  });

  testWidgets(
    'keeps overflowing children of non-clipping Stack when parent is outside clipRect',
    (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Align(
            alignment: Alignment.topLeft,
            child: Stack(
              clipBehavior: Clip.none,
              children: <Widget>[
                Positioned(
                  left: -120,
                  top: 20,
                  width: 40,
                  height: 40,
                  child: Stack(
                    key: const ValueKey<String>('offscreen-stack'),
                    clipBehavior: Clip.none,
                    children: <Widget>[
                      Positioned(
                        left: 160,
                        top: 0,
                        width: 30,
                        height: 30,
                        child: Container(
                          key: const ValueKey<String>('overflow-child'),
                          color: const Color(0xFF00AAFF),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      );

      final root = tester.element(find.byType(Align));
      final snapshot = CockpitStyleInspector.collect(
        root,
        viewportSize: const Size(200, 200),
      );
      final nodes = _flatten(snapshot.nodes);
      final keys = nodes.map((n) => n.key).whereType<String>().toSet();
      expect(keys, isNot(contains('offscreen-stack')));
      expect(keys, contains('overflow-child'));
      final child = nodes.firstWhere((n) => n.key == 'overflow-child');
      expect(child.rect.x, 40);
      expect(child.rect.y, 20);
    },
  );

  testWidgets(
    'maps textField semantics to input and link semantics to button',
    (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Column(
              children: <Widget>[
                Semantics(
                  key: const ValueKey<String>('field'),
                  textField: true,
                  child: const Text('Email'),
                ),
                Semantics(
                  key: const ValueKey<String>('link'),
                  link: true,
                  child: const Text('Docs'),
                ),
              ],
            ),
          ),
        ),
      );

      final snapshot = CockpitStyleInspector.collect(
        tester.element(find.byType(Scaffold)),
        viewportSize: const Size(800, 600),
      );
      final nodes = _flatten(snapshot.nodes);
      expect(nodes.firstWhere((n) => n.key == 'field').role, 'input');
      expect(nodes.firstWhere((n) => n.key == 'link').role, 'button');
    },
  );
}

List<CockpitStyleNode> _flatten(List<CockpitStyleNode> nodes) {
  final out = <CockpitStyleNode>[];
  void walk(CockpitStyleNode node) {
    out.add(node);
    for (final child in node.children) {
      walk(child);
    }
  }

  for (final node in nodes) {
    walk(node);
  }
  return out;
}
