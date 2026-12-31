import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

const _skillRoots = <String>[
  'skills/cockpit',
  '.agents/skills/cockpit',
  '.kiro/skills/cockpit',
  '.claude/skills/cockpit',
  '.cursor/skills/cockpit',
  '.cline/skills/cockpit',
  '.opencode/skills/cockpit',
  '.omp/skills/cockpit',
  '.pi/skills/cockpit',
  'plugins/claude-code/cockpit/skills/cockpit',
  'plugins/codex/cockpit/skills/cockpit',
  'plugins/kiro/cockpit/skills/cockpit',
];

void main() {
  final repositoryRoot = Directory.current.absolute.path;

  String read(String path) => File('$repositoryRoot/$path').readAsStringSync();

  test('all distributed skills are exact minimal mirrors', () {
    final canonicalRoot = Directory('$repositoryRoot/${_skillRoots.first}');
    expect(
      canonicalRoot.existsSync(),
      isTrue,
      reason: 'Canonical skill root ${_skillRoots.first} must exist.',
    );
    final canonicalFiles = _relativeFiles(repositoryRoot, _skillRoots.first);
    expect(
      canonicalFiles,
      isNotEmpty,
      reason: 'Canonical skill root must not be empty.',
    );
    expect(
      canonicalFiles,
      containsAll(<String>[
        'SKILL.md',
        'INSTALL.md',
        'references/cockpit.test.v2.schema.json',
        'references/cockpit.world.v1.schema.json',
      ]),
      reason: 'Canonical skill root is missing expected core files.',
    );

    for (final root in _skillRoots) {
      final mirrorDir = Directory('$repositoryRoot/$root');
      expect(
        mirrorDir.existsSync(),
        isTrue,
        reason: '$root must exist as a directory.',
      );
      expect(
        mirrorDir
            .listSync(recursive: true, followLinks: false)
            .whereType<Link>(),
        isEmpty,
        reason: '$root must not contain symlinks.',
      );
      expect(
        _relativeFiles(repositoryRoot, root),
        canonicalFiles,
        reason: '$root must contain the complete deployable skill.',
      );
      for (final relativePath in canonicalFiles) {
        expect(
          File('$repositoryRoot/$root/$relativePath').readAsBytesSync(),
          File(
            '$repositoryRoot/${_skillRoots.first}/$relativePath',
          ).readAsBytesSync(),
          reason: '$root/$relativePath',
        );
      }
    }
  });

  test('skill teaches the short Flutter development workflow', () {
    final skill = read('${_skillRoots.first}/SKILL.md');
    final frontmatterEnd = skill.indexOf('\n---\n', 4);

    expect(skill, startsWith('---\n'));
    expect(frontmatterEnd, greaterThan(0));
    final frontmatter = skill.substring(4, frontmatterEnd).split('\n');
    expect(frontmatter, hasLength(2));
    expect(frontmatter.first, 'name: cockpit');
    expect(
      frontmatter.last,
      allOf(
        startsWith('description: Use only when '),
        contains('explicitly asks to use Cockpit'),
        contains('do not activate for generic app, Flutter, UI, or E2E work'),
      ),
    );

    for (final contract in <String>[
      'cockpit dev',
      'Flutter Fast Path',
      'cockpit dev start',
      'rejects it during\nbridge-shell preflight before launching Flutter',
      'Development handles are short lowercase base-36 values',
      '--session HANDLE',
      'The selection persists',
      'cockpit dev status',
      'cockpit dev inspect',
      'cockpit dev tree',
      'cockpit dev open',
      'source is the default locator channel during\ndevelopment',
      'execute the action without a pre-inspect round trip',
      'runtime facts source cannot determine',
      'mounted Flutter Element targets',
      'independent of developer-authored\nSemantics',
      'shortest stable `sel`',
      'selector condition\nintersects',
      '`Dialog >> FilledButton["Continue"]`',
      '`[*="Save"]`',
      '`Button["Item"]:nth(2)`',
      'Both structural views print only the verified absolute artifact path',
      '`nearest` also verifies\nthe real hit test',
      'automatically tries\nthe opposite direction',
      'equal matches fail',
      'cockpit dev reload',
      'starts a fresh runtime-diagnostic generation',
      'raised after the reload remains visible and disqualifying',
      'cockpit dev restart',
      'cockpit dev viewport',
      'cockpit dev screenshot',
      'Android/iOS capture the system screen first',
      'Desktop/Web capture Flutter first',
      'cockpit dev diagnose',
      'port changes keep the existing handle',
      'current screenshot',
      'Unexpected-State Recovery',
      'Do not repeat the\nfailed action blindly',
      'developmentTargetUnavailable',
      'cockpit target discover',
      'default bounded `mounted` targets',
      'cockpit dev dismiss',
      'cockpit dev back',
      'resolveBlockers',
      'cockpit dev recover --dialog dismiss',
      'never launch a second app as recovery',
      'treat it as committed',
      'cockpit session show',
      'Do not clear app data',
      'Prove recovery before resuming the original flow',
      'cockpit update',
      'Brief canonical LON',
      'LON may table-encode repeated object arrays',
      'The first row declares columns',
      'never request JSON merely because it is structured',
      'only on a pipeline that uses `jq`',
      "cockpit dev status --format json | jq '.lifecycle'",
      '`input.fields`',
      'updates the CLI and Supervisor',
      'Do not manually delete Cockpit home data',
      '--format',
      '--view',
      'Icon-only controls expose readable tooltips',
      'merged ancestor `Semantics` never makes\npassive descendants actionable',
      '`IgnorePointer(ignoring:\ntrue)` or `AbsorbPointer(absorbing: true)`',
      'multiple delegated controls leave state unresolved instead\nof guessing',
      "Execute only the `sel` whose own `can` advertises the command",
      'Add an option only when it changes the requested\nbehavior',
      'references/flutter.md',
      'references/environments.md',
    ]) {
      expect(skill, contains(contract), reason: contract);
    }
  });

  test('skill omits defaults and retired format-specific input flags', () {
    final distribution = _skillRoots
        .expand(
          (root) => _relativeFiles(repositoryRoot, root)
              .where((path) => path.endsWith('.md'))
              .map((path) => read('$root/$path')),
        )
        .join('\n');

    for (final retired in <String>[
      '--stdout-format',
      '--detail',
      '--verbosity',
      '--input-json',
      '--inputs-json',
      'authorizationMode',
    ]) {
      expect(distribution, isNot(contains(retired)), reason: retired);
    }

    final examples = RegExp(
      r'```bash\n([\s\S]*?)\n```',
    ).allMatches(distribution).map((match) => match.group(1)!).join('\n');
    for (final line
        in examples
            .split('\n')
            .where((line) => line.contains('--format json'))) {
      expect(
        line,
        contains('| jq'),
        reason: 'JSON example requires an explicit JSON consumer: $line',
      );
    }
    for (final redundantDefault in <String>[
      '--view brief',
      '--format lon',
      '--session s1',
      '--quiet-ms 500',
      '--direction down',
      '--format yaml',
    ]) {
      expect(
        examples,
        isNot(contains(redundantDefault)),
        reason: redundantDefault,
      );
    }

    expect(distribution, contains('lon|json|yaml|jsonl|path|none'));
    expect(distribution, contains('--input \'{width:800 height:600}\''));
    expect(distribution, contains('LON, JSON, or YAML'));
  });

  test('skill distribution contains no retired client surface', () {
    final distribution = _skillRoots
        .expand(
          (root) => _relativeFiles(
            repositoryRoot,
            root,
          ).map((path) => read('$root/$path')),
        )
        .join('\n');

    for (final retired in <String>[
      'launch-app',
      'read-app',
      'run-script',
      'run-task',
      'validate-task',
      'control-workflow',
      'task-run-bundle',
      'latest-task',
      'live-run',
      'Maestro',
      'Dify',
      'cockpit raw',
      'cockpit exec',
    ]) {
      expect(distribution, isNot(contains(retired)), reason: retired);
    }
  });

  test('skill is self-contained after isolated installation', () {
    final canonicalRoot = '$repositoryRoot/${_skillRoots.first}';
    final textFiles = _relativeFiles(
      repositoryRoot,
      _skillRoots.first,
    ).where((path) => path.endsWith('.md') || path.endsWith('.yaml'));

    for (final relativePath in textFiles) {
      final source = read('${_skillRoots.first}/$relativePath');
      for (final forbidden in <String>[
        'packages/cockpit',
        'packages/flutter_cockpit',
        'docs/contracts/',
        'examples/cockpit_demo',
      ]) {
        expect(
          source,
          isNot(contains(forbidden)),
          reason: '$relativePath depends on repository-only path $forbidden',
        );
      }
      for (final match in RegExp(r'\[[^\]]+\]\(([^)]+)\)').allMatches(source)) {
        final target = match.group(1)!;
        if (target.startsWith('#') || Uri.tryParse(target)?.hasScheme == true) {
          continue;
        }
        final path = target.split('#').first;
        final resolved = File(
          '${File('$canonicalRoot/$relativePath').parent.path}/$path',
        ).absolute.uri.normalizePath().toFilePath();
        expect(
          FileSystemEntity.typeSync(resolved),
          isNot(FileSystemEntityType.notFound),
          reason: '$relativePath links to missing skill-local file $target',
        );
        expect(
          Uri.file(resolved).path.startsWith(Uri.file(canonicalRoot).path),
          isTrue,
          reason: '$relativePath links outside the installed skill: $target',
        );
      }
    }

    expect(
      Directory(
        canonicalRoot,
      ).listSync(recursive: true, followLinks: false).whereType<Link>(),
      isEmpty,
      reason: 'The installed skill must not depend on external symlinks.',
    );
  });

  test('skill bundles the authoritative authoring schema', () {
    final protocol = read('${_skillRoots.first}/references/protocol.md');

    for (final authority in <String>[
      'cockpit.test.v2.schema.json',
      'cockpit help',
      'op list',
      'target inspect',
      'SSE sequence numbers are monotonic and resumable',
      'session affinity',
      'SHA-256',
    ]) {
      expect(protocol, contains(authority), reason: authority);
    }

    expect(
      File(
        '$repositoryRoot/${_skillRoots.first}/references/'
        'cockpit.test.v2.schema.json',
      ).readAsBytesSync(),
      File(
        '$repositoryRoot/packages/cockpit_protocol/schema/'
        'cockpit.test.v2.schema.json',
      ).readAsBytesSync(),
    );
  });

  test('skill keeps E2E mutation retries state-safe', () {
    final guidance = read('${_skillRoots.first}/references/e2e.md');

    for (final contract in <String>[
      '`retry` always restarts its complete nested sequence',
      'execute the mutation once, then retry only\nread-only observation',
      'a transport timeout does not prove that the mutation\nwas not committed',
      'inspect the current route or target first',
    ]) {
      expect(guidance, contains(contract), reason: contract);
    }
  });

  test('skill includes an executable Flutter development-shell workflow', () {
    final flutter = read('${_skillRoots.first}/references/flutter.md');

    for (final requirement in <String>[
      'flutter_cockpit: any',
      'cockpit/main.dart',
      'FlutterCockpitApp',
      'CockpitRemoteSessionConfiguration.resolveFromEnvironment',
      'FlutterCockpit.createNavigatorObserver()',
      'cockpit dev start',
      'cockpit dev inspect',
      'cockpit dev reload',
      'one short base-36 handle',
      'manually register workspace',
      'bindRouteInformationProvider',
      'setCurrentRouteName',
    ]) {
      expect(flutter, contains(requirement), reason: requirement);
    }
  });

  test('skill bundles version-independent installation guidance', () {
    final install = read('${_skillRoots.first}/INSTALL.md');

    for (final requirement in <String>[
      'First fetch and read the complete Cockpit installation guide',
      'curl -fsSL https://raw.githubusercontent.com/cockpit-dev/cockpit/main/'
          'skills/cockpit/INSTALL.md',
      'install or update the Cockpit runtime once',
      'Use CLI + Skill as the default control surface',
      'configure one Cockpit MCP server',
      'Do not configure a second MCP server or duplicate Skill copy',
      'one active AI control surface',
      'whole directory',
      'dart pub global activate cockpit any',
      'codex plugin marketplace upgrade cockpit',
      'cockpit_mcp',
      'Cursor',
      'Kiro',
      'OpenCode',
      'GitHub Copilot CLI',
      'Windsurf',
      'Roo Code',
      'Pi has no built-in MCP client',
      '.omp/mcp.json',
      '.cline/skills/cockpit',
      'agents/',
      'assets/',
      'references/',
    ]) {
      expect(install, contains(requirement), reason: requirement);
    }
  });

  test('skill command examples match the current CLI parser', () {
    final development = read('${_skillRoots.first}/references/dev.md');
    final environments = read(
      '${_skillRoots.first}/references/environments.md',
    );

    expect(development, contains('cockpit dev start'));
    expect(development, contains('cockpit dev reload'));
    expect(development, contains('Unexpected UI Or Flow Drift'));
    expect(development, contains('bounded observe-decide-prove loop'));
    expect(development, contains('cockpit dev dismiss'));
    expect(development, contains('resolveBlockers'));
    expect(development, contains('macosSessionLocked'));
    expect(development, contains('Unlock the desktop'));
    expect(development, contains('cockpit dev recover --dialog dismiss'));
    expect(development, contains('Do not chain speculative taps'));
    expect(development, contains('Treat the mutation as committed'));
    expect(development, contains('cockpit session show HANDLE'));
    expect(
      development,
      contains('returned recovery `next` stay scoped to\nthat exact handle'),
    );
    expect(development, contains('Cockpit owns scroll-container discovery'));
    expect(
      development,
      contains('Hot reload begins a new runtime-diagnostic generation'),
    );
    expect(development, contains('fixed Flutter overlay wins the hit test'));
    expect(
      development,
      contains('automatically starts a search in the opposite\ndirection'),
    );
    expect(development, isNot(contains('explicit scroll-container locator')));
    expect(development, contains('Do not clear app data'));
    expect(development, contains('never reads a keychain or secret store'));
    expect(
      development,
      contains('no custom launch values were used; otherwise require'),
    );
    expect(development, contains('cockpit dev start --session HANDLE'));
    expect(development, isNot(contains('stored non-secret launch')));
    expect(development, contains('native driver or system action'));
    expect(development, isNot(contains('credential vault')));
    expect(development, isNot(contains('--session s1')));
    expect(development, isNot(contains('--quiet-ms 500')));
    expect(environments, contains('## Contents'));
    expect(environments, contains('cockpit help'));
    expect(environments, isNot(contains('cockpit --version')));

    final flutter = read('${_skillRoots.first}/references/flutter.md');
    final protocol = read('${_skillRoots.first}/references/protocol.md');
    expect(flutter, contains('native driver or system action'));
    expect(flutter, isNot(contains('native/system')));
    final flutterTest = read('${_skillRoots.first}/references/flutter-test.md');
    expect(flutterTest, contains('cockpit.debugger.status'));
    expect(flutterTest, contains('cockpit.debugger.evaluateInFrame'));
    expect(flutterTest, contains('`callServiceExtension`'));
    expect(
      protocol,
      contains('cockpit target inspect --target-id TARGET --profile inspect'),
    );
    expect(protocol, isNot(contains('minimal|inspect')));
  });

  test('skill includes platform environment recovery guidance', () {
    final environments = read(
      '${_skillRoots.first}/references/environments.md',
    );

    for (final requirement in <String>[
      '## Android',
      'adb devices -l',
      '## iOS And iPadOS',
      'WebDriverAgent',
      'curl --fail http://127.0.0.1:8100/status',
      'Swift Package Manager',
      'CocoaPods',
      'enable-swift-package-manager: false',
      'FlutterGeneratedPluginSwiftPackage',
      '## macOS',
      'Accessibility',
      '## Parallel Projects And Devices',
      'auth: yolo',
    ]) {
      expect(environments, contains(requirement), reason: requirement);
    }
  });

  test('referenced OpenAPI and schemas expose the complete 2.0 resources', () {
    final openApi = _json(
      read('packages/cockpit_protocol/openapi/cockpit.v2.openapi.json'),
    );
    final foundation = _json(
      read(
        'packages/cockpit_protocol/schema/'
        'cockpit.foundation.v2.schema.json',
      ),
    );
    final testDocument = _json(
      read('packages/cockpit_protocol/schema/cockpit.test.v2.schema.json'),
    );

    expect(openApi['openapi'], '3.1.0');
    expect((openApi['info'] as Map<String, Object?>)['version'], '2.0.0');
    final paths = (openApi['paths'] as Map<String, Object?>).keys;
    for (final path in <String>[
      '/api/v2/workspaces',
      '/api/v2/workspaces/{workspaceId}/operations',
      '/api/v2/workspaces/{workspaceId}/targets',
      '/api/v2/workspaces/{workspaceId}/cases',
      '/api/v2/workspaces/{workspaceId}/runs',
      '/api/v2/runs/{runId}/events',
      '/api/v2/runs/{runId}/report',
      '/api/v2/runs/{runId}/artifacts/{artifactId}',
    ]) {
      expect(paths, contains(path), reason: path);
    }

    expect(
      foundation[r'$schema'],
      'https://json-schema.org/draft/2020-12/schema',
    );
    final foundationDefinitions =
        (foundation[r'$defs'] as Map<String, Object?>).keys;
    for (final definition in <String>[
      'WorkspaceResource',
      'AutomationTargetResource',
      'OperationDescriptor',
      'RunResource',
      'ArtifactResource',
    ]) {
      expect(foundationDefinitions, contains(definition), reason: definition);
    }

    expect(
      testDocument[r'$schema'],
      'https://json-schema.org/draft/2020-12/schema',
    );
    expect(testDocument['oneOf'], <Object?>[
      <String, Object?>{r'$ref': r'#/$defs/project'},
      <String, Object?>{r'$ref': r'#/$defs/suite'},
      <String, Object?>{r'$ref': r'#/$defs/case'},
    ]);
    final testDefinitions =
        (testDocument[r'$defs'] as Map<String, Object?>).keys;
    for (final definition in <String>[
      'project',
      'suite',
      'case',
      'suiteReport',
      'caseReport',
    ]) {
      expect(testDefinitions, contains(definition), reason: definition);
    }
  });
}

Map<String, Object?> _json(String source) =>
    jsonDecode(source) as Map<String, Object?>;

List<String> _relativeFiles(String repositoryRoot, String directory) {
  final absoluteRoot = '$repositoryRoot/$directory';
  final files =
      Directory(absoluteRoot)
          .listSync(recursive: true)
          .whereType<File>()
          .map(
            (file) => file.absolute.path
                .substring(absoluteRoot.length + 1)
                .replaceAll('\\', '/'),
          )
          .toList()
        ..sort();
  return files;
}
