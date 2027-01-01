import 'package:flutter/material.dart';
import 'package:flutter_cockpit/flutter_cockpit_flutter.dart';
import 'package:flutter_cockpit/src/executor/in_app/cockpit_text_input_command_executor.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test(
    'routes text-input family commands to the configured handlers',
    () async {
      final handled = <CockpitCommandType>[];
      final executor = CockpitTextInputCommandExecutor(
        enterText: _handlerFor(handled),
        eraseText: _handlerFor(handled),
        copyText: _handlerFor(handled),
        pasteText: _handlerFor(handled),
        focusTextInput: _handlerFor(handled),
        setTextEditingValue: _handlerFor(handled),
        sendTextInputAction: _handlerFor(handled),
        sendKeyEvent: _handlerFor(handled),
        sendKeyDownEvent: _handlerFor(handled),
        sendKeyUpEvent: _handlerFor(handled),
      );

      await executor.execute(
        CockpitCommand(
          commandId: 'cmd-key-down',
          commandType: CockpitCommandType.sendKeyDownEvent,
        ),
        Stopwatch()..start(),
      );

      expect(handled, <CockpitCommandType>[
        CockpitCommandType.sendKeyDownEvent,
      ]);
    },
  );

  testWidgets(
    'enterText and setTextEditingValue support CJK, emoji, multiline, and IME composing ranges',
    (tester) async {
      final controller = TextEditingController();
      addTearDown(controller.dispose);

      await tester.pumpWidget(
        CockpitSurface(
          routeName: '/form',
          child: MaterialApp(
            home: Scaffold(
              body: Padding(
                padding: const EdgeInsets.all(16),
                child: TextField(
                  key: const ValueKey<String>('editor'),
                  controller: controller,
                  maxLines: 4,
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final surface = tester.state<CockpitSurfaceState>(
        find.byType(CockpitSurface),
      );
      final executor = InAppCockpitCommandExecutor(
        registry: surface.registry,
        rootContextProvider: () => surface.context,
        postActionSettler: () async {},
        waitTickHandler: (_) async {},
      );

      // Multiline CJK + emoji via enterText.
      const multilineText = '你好世界\n🚀 Cockpit 测试';
      final enterResult = await executor.execute(
        CockpitCommand(
          commandId: 'enter-cjk-emoji',
          commandType: CockpitCommandType.enterText,
          locator: const CockpitLocator(key: 'editor'),
          parameters: const <String, Object?>{'text': multilineText},
        ),
      );
      await tester.pump();
      expect(enterResult.success, isTrue, reason: enterResult.error?.message);
      expect(controller.text, multilineText);

      // IME composingBase/composingExtent via setTextEditingValue.
      const imeText = '你好pinyin';
      final imeResult = await executor.execute(
        CockpitCommand(
          commandId: 'set-ime-composing',
          commandType: CockpitCommandType.setTextEditingValue,
          locator: const CockpitLocator(key: 'editor'),
          parameters: const <String, Object?>{
            'text': imeText,
            'selectionBase': imeText.length,
            'selectionExtent': imeText.length,
            'composingBase': 2,
            'composingExtent': imeText.length,
          },
        ),
      );
      await tester.pump();
      expect(imeResult.success, isTrue, reason: imeResult.error?.message);
      expect(controller.value.text, imeText);
      expect(
        controller.value.composing,
        const TextRange(start: 2, end: imeText.length),
      );
    },
  );

  testWidgets(
    'eraseText rejects character-count erase on obscured target without EditableText',
    (tester) async {
      await tester.pumpWidget(
        const MaterialApp(home: Scaffold(body: SizedBox.shrink())),
      );
      final registry = CockpitTargetRegistry(routeName: '/auth');
      registry.register(
        CockpitTarget(
          registrationId: 'pwd',
          cockpitId: 'password-field',
          routeName: '/auth',
          text: '••••••',
          supportedCommands: const <CockpitCommandType>{
            CockpitCommandType.enterText,
            CockpitCommandType.eraseText,
          },
          control: const CockpitControlState(value: '••••••', obscured: true),
        ),
      );
      final executor = InAppCockpitCommandExecutor(
        registry: registry,
        rootContextProvider: () => tester.element(find.byType(MaterialApp)),
        postActionSettler: () async {},
        waitTickHandler: (_) async {},
      );

      final result = await executor.execute(
        CockpitCommand(
          commandId: 'erase-obscured',
          commandType: CockpitCommandType.eraseText,
          locator: const CockpitLocator(cockpitId: 'password-field'),
          parameters: const <String, Object?>{'characters': 2},
        ),
      );
      expect(result.success, isFalse);
      expect(result.error?.message, contains('obscured'));
    },
  );
}

Future<CockpitCommandExecution> Function(CockpitCommand, Stopwatch) _handlerFor(
  List<CockpitCommandType> handled,
) {
  return (command, stopwatch) async {
    handled.add(command.commandType);
    return CockpitCommandExecution(
      result: CockpitCommandResult(
        success: true,
        commandId: command.commandId,
        commandType: command.commandType,
        durationMs: stopwatch.elapsedMilliseconds,
      ),
    );
  };
}
