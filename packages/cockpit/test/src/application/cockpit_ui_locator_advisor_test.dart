import 'package:cockpit_protocol/cockpit_protocol.dart';
import 'package:cockpit/src/application/cockpit_ui_locator_advisor.dart';
import 'package:test/test.dart';

CockpitSnapshotTarget _target(
  String registrationId, {
  String? text,
  String? keyValue,
  String? typeName,
  bool visible = true,
  bool covered = false,
  List<CockpitCommandType> commands = const <CockpitCommandType>[],
  CockpitControlState? control,
  double dy = 0,
  double dx = 0,
}) {
  return CockpitSnapshotTarget(
    registrationId: registrationId,
    keyValue: keyValue,
    text: text,
    typeName: typeName,
    routeName: '/page',
    visible: visible,
    coveredByOverlay: covered,
    supportedCommands: commands,
    control: control,
    layout: CockpitSnapshotLayout(
      width: 80,
      height: 40,
      dx: dx,
      dy: dy,
      constraintsSummary: 'min:0.0x0.0 max:inf xinf',
    ),
  );
}

List<Map<String, Object?>> _rows(Map<String, Object?> index) =>
    (index['targets']! as List<Object?>).cast<Map<String, Object?>>().toList(
      growable: false,
    );

/// Text rows fold their text into `sel` and omit a duplicate `label`, so rows
/// are identified by whichever field carries the visible text.
List<String> _rowLabels(Map<String, Object?> index) => _rows(
  index,
).map((row) => (row['label'] ?? row['sel']).toString()).toList(growable: false);

void main() {
  test('surface index lists passive text alongside controls', () {
    final index = cockpitBuildUiTargetIndex(
      CockpitSnapshot(
        routeName: '/page',
        visibleTargets: <CockpitSnapshotTarget>[
          _target('native.title', text: 'Inbox', typeName: 'Text', dy: 8),
          _target(
            'native.open-button',
            text: 'Open',
            typeName: 'FilledButton',
            commands: const <CockpitCommandType>[CockpitCommandType.tap],
            dy: 64,
          ),
        ],
      ),
    );

    final rows = _rows(index);
    expect(rows, hasLength(2));
    expect(rows.first['sel'], 'Inbox');
    expect(rows.first.containsKey('can'), isFalse);
    expect(rows.first['tap'], 'label');
    expect(rows.last['label'], 'Open');
    expect(rows.last['can'], 'tap');
    expect(rows.last['tap'], 'control');
  });

  test('tap resolves to the control row when a label shadows a control', () {
    // When a text label sits beside its tappable control (the common
    // bottom-navigation shape), the operation map must tell the caller which
    // row actually owns the handler so `dev tap` does not hit the label.
    final index = cockpitBuildUiTargetIndex(
      CockpitSnapshot(
        routeName: '/page',
        visibleTargets: <CockpitSnapshotTarget>[
          _target(
            'native.tab-wallets',
            text: 'Wallets',
            typeName: 'TextButton',
            keyValue: 'tab-wallets',
            commands: const <CockpitCommandType>[CockpitCommandType.tap],
            dy: 560,
          ),
          _target(
            'native.wallets-label',
            text: 'Wallets',
            typeName: 'Text',
            dy: 560,
          ),
        ],
      ),
    );

    final rows = _rows(index);
    expect(rows, hasLength(1));
    expect(rows.first['tap'], 'control');
    expect(rows.first['can'], 'tap');
  });

  test('surface index orders visible, covered, then offscreen rows', () {
    final index = cockpitBuildUiTargetIndex(
      CockpitSnapshot(
        routeName: '/page',
        visibleTargets: <CockpitSnapshotTarget>[
          _target(
            'native.offscreen-action',
            text: 'Deep action',
            keyValue: 'offscreen-action',
            typeName: 'FilledButton',
            visible: false,
            commands: const <CockpitCommandType>[CockpitCommandType.tap],
            dy: 600,
          ),
          _target(
            'native.covered-action',
            text: 'Covered save',
            keyValue: 'covered-save',
            typeName: 'FilledButton',
            covered: true,
            commands: const <CockpitCommandType>[CockpitCommandType.tap],
            dy: 120,
          ),
          _target(
            'native.dialog-action',
            text: 'Confirm',
            keyValue: 'dialog-confirm',
            typeName: 'FilledButton',
            commands: const <CockpitCommandType>[CockpitCommandType.tap],
            dy: 200,
          ),
        ],
      ),
    );

    final rows = _rows(index);
    expect(
      _rowLabels(index),
      orderedEquals(<String>['Confirm', 'Covered save', 'Deep action']),
    );
    expect(rows[0]['state'], isNull);
    expect(rows[1]['state'], 'covered');
    expect(rows[2]['state'], 'offscreen');
    expect(index['offscreen'], 1);
    expect(index['covered'], 1);
  });

  test('live refs stay limited to currently visible controls', () {
    final index = cockpitBuildUiTargetIndex(
      CockpitSnapshot(
        routeName: '/page',
        visibleTargets: <CockpitSnapshotTarget>[
          _target(
            'native.visible-button',
            text: 'Open',
            keyValue: 'visible-open',
            typeName: 'FilledButton',
            commands: const <CockpitCommandType>[CockpitCommandType.tap],
            dy: 10,
          ),
          _target(
            'native.offscreen-button',
            text: 'Deep',
            keyValue: 'offscreen-open',
            typeName: 'FilledButton',
            visible: false,
            commands: const <CockpitCommandType>[CockpitCommandType.tap],
            dy: 900,
          ),
        ],
      ),
    );

    final rows = _rows(index);
    expect(rows.first['sel'].toString().startsWith(':'), isTrue);
    expect(rows.last['sel'].toString().startsWith(':'), isFalse);
  });

  test('text shadowed by an actionable control stays hidden', () {
    final index = cockpitBuildUiTargetIndex(
      CockpitSnapshot(
        routeName: '/page',
        visibleTargets: <CockpitSnapshotTarget>[
          _target(
            'native.open-button',
            text: 'Open',
            keyValue: 'open-button',
            typeName: 'FilledButton',
            commands: const <CockpitCommandType>[CockpitCommandType.tap],
            dy: 100,
          ),
          _target('native.open-text', text: 'Open', typeName: 'Text', dy: 100),
          _target('native.page-title', text: 'Board', typeName: 'Text', dy: 4),
        ],
      ),
    );

    final labels = _rowLabels(index)..sort();
    expect(labels, orderedEquals(<String>['Board', 'Open']));
  });

  test(
    'suppresses Semantics rows mirroring control semanticId and offscreen duplicates',
    () {
      final index = cockpitBuildUiTargetIndex(
        CockpitSnapshot(
          routeName: '/inbox',
          visibleTargets: <CockpitSnapshotTarget>[
            CockpitSnapshotTarget(
              registrationId: 'task-control',
              semanticId: 'Open task Verify Drift world seed',
              text: 'Verify Drift world seed Open',
              typeName: 'InkWell',
              routeName: '/inbox',
              scrollablePath: '/inbox/list',
              supportedCommands: const <CockpitCommandType>[
                CockpitCommandType.tap,
              ],
              layout: const CockpitSnapshotLayout(
                width: 300,
                height: 64,
                dx: 16,
                dy: 120,
                constraintsSummary: 'tight',
              ),
            ),
            CockpitSnapshotTarget(
              registrationId: 'task-semantics',
              semanticId: 'Open task Verify Drift world seed',
              text: 'Open task Verify Drift world seed',
              typeName: 'Semantics',
              routeName: '/inbox',
              scrollablePath: '/inbox/list',
              layout: const CockpitSnapshotLayout(
                width: 300,
                height: 64,
                dx: 16,
                dy: 120,
                constraintsSummary: 'tight',
              ),
            ),
            CockpitSnapshotTarget(
              registrationId: 'offscreen-create',
              text: 'Create task',
              typeName: 'FilledButton',
              routeName: '/inbox',
              scrollablePath: '/inbox/list',
              visible: false,
              supportedCommands: const <CockpitCommandType>[
                CockpitCommandType.tap,
              ],
            ),
            CockpitSnapshotTarget(
              registrationId: 'offscreen-create-label',
              text: 'Create task',
              typeName: 'Text',
              routeName: '/inbox',
              scrollablePath: '/inbox/list',
              visible: false,
            ),
            CockpitSnapshotTarget(
              registrationId: 'standalone-heading',
              text: 'Create task',
              typeName: 'Text',
              routeName: '/inbox',
              scrollablePath: '/inbox/list',
              layout: const CockpitSnapshotLayout(
                width: 200,
                height: 32,
                dx: 16,
                dy: 12,
                constraintsSummary: 'tight',
              ),
            ),
          ],
        ),
      );

      final rows = _rows(index);
      expect(rows.where((row) => row['tap'] == 'control'), hasLength(2));
      expect(
        rows.where(
          (row) =>
              row['label'] == 'Open task Verify Drift world seed' &&
              row['tap'] == 'label',
        ),
        isEmpty,
      );
      expect(
        rows.where(
          (row) => row['sel'] == 'Create task' && row['state'] == 'offscreen',
        ),
        isEmpty,
      );
      expect(
        rows.where(
          (row) =>
              row['tap'] == 'label' &&
              (row['label'] == 'Create task' ||
                  row['sel'] == 'text["Create task"]' ||
                  row['sel'] == 'Create task'),
        ),
        hasLength(1),
      );
    },
  );

  test(
    'dev inspect prefers concise role selector tab["Inbox"] over AppBar Text collision',
    () {
      final result = cockpitBuildUiLocatorMatches(
        CockpitSnapshot(
          routeName: '/inbox',
          visibleTargets: <CockpitSnapshotTarget>[
            _target('appbar-title', text: 'Inbox', typeName: 'Text', dy: 12),
            _target(
              'bottom-tab',
              text: 'Inbox',
              typeName: 'NavigationDestination',
              commands: const <CockpitCommandType>[CockpitCommandType.tap],
              dy: 760,
            ),
          ],
        ),
        'Inbox',
      );

      expect(result['count'], 2);
      final matches = (result['matches']! as List<Object?>)
          .cast<Map<String, Object?>>();
      final tab = matches.firstWhere((match) => match['tap'] == 'control');
      final title = matches.firstWhere((match) => match['tap'] == 'label');
      expect(tab['sel'], 'tab["Inbox"]');
      expect(title['sel'], 'text["Inbox"]');
    },
  );

  test(
    'dev inspect recommends explicit canonical and custom role selectors',
    () {
      final result = cockpitBuildUiTargetIndex(
        CockpitSnapshot(
          routeName: '/custom',
          visibleTargets: <CockpitSnapshotTarget>[
            CockpitSnapshotTarget(
              registrationId: 'custom-switch',
              text: 'Dark mode',
              typeName: 'GestureDetector',
              role: 'switch',
              routeName: '/custom',
              supportedCommands: const <CockpitCommandType>[
                CockpitCommandType.tap,
              ],
            ),
            CockpitSnapshotTarget(
              registrationId: 'custom-radio',
              text: 'Express',
              typeName: 'GestureDetector',
              role: 'radio',
              routeName: '/custom',
              supportedCommands: const <CockpitCommandType>[
                CockpitCommandType.tap,
              ],
            ),
            CockpitSnapshotTarget(
              registrationId: 'custom-slider',
              text: 'Volume',
              typeName: 'GestureDetector',
              role: 'slider',
              routeName: '/custom',
              supportedCommands: const <CockpitCommandType>[
                CockpitCommandType.drag,
              ],
            ),
            CockpitSnapshotTarget(
              registrationId: 'chart-bar',
              text: 'urgent priority bar',
              typeName: 'CustomPaint',
              role: 'chartBar',
              routeName: '/custom',
              supportedCommands: const <CockpitCommandType>[
                CockpitCommandType.tap,
              ],
            ),
          ],
        ),
      );
      expect(result['count'], 4);

      for (final expected in <(String, String)>[
        ('Dark mode', 'switch["Dark mode"]'),
        ('Express', 'radio["Express"]'),
        ('Volume', 'slider["Volume"]'),
        ('urgent priority bar', '["urgent priority bar"][role="chartbar"]'),
      ]) {
        final inspected = cockpitBuildUiLocatorMatches(
          CockpitSnapshot(
            routeName: '/custom',
            visibleTargets: <CockpitSnapshotTarget>[
              CockpitSnapshotTarget(
                registrationId: 'target-${expected.$1}',
                text: expected.$1,
                typeName: expected.$1 == 'urgent priority bar'
                    ? 'CustomPaint'
                    : 'GestureDetector',
                role: switch (expected.$1) {
                  'Dark mode' => 'switch',
                  'Express' => 'radio',
                  'Volume' => 'slider',
                  _ => 'chartBar',
                },
                routeName: '/custom',
                supportedCommands: const <CockpitCommandType>[
                  CockpitCommandType.tap,
                ],
              ),
              CockpitSnapshotTarget(
                registrationId: 'label-${expected.$1}',
                text: expected.$1,
                typeName: 'Text',
                routeName: '/custom',
              ),
            ],
          ),
          expected.$1,
        );
        final matches = (inspected['matches']! as List<Object?>)
            .cast<Map<String, Object?>>();
        final control = matches.firstWhere(
          (match) => match['tap'] == 'control',
        );
        expect(control['sel'], expected.$2);
      }
    },
  );
}
