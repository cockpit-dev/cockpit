import 'dart:io';

import 'package:cockpit/cockpit.dart';

Future<void> main(List<String> args) async {
  final runner = CockpitCommandRunner();
  if (args.isNotEmpty) {
    exitCode = await runner.run(args);
    return;
  }

  stdout.writeln('Cockpit host tooling example');
  stdout.writeln('');
  stdout.writeln('Cockpit fast path:');
  stdout.writeln('  cockpit dev start');
  stdout.writeln('  cockpit dev status');
  stdout.writeln('  cockpit dev inspect');
  stdout.writeln('  cockpit dev world status');
  stdout.writeln('  cockpit dev screenshot');
  stdout.writeln('  cockpit verify --profile smoke --shard 1/3');
  stdout.writeln(
    '  cockpit report merge --inputs shard-1,shard-2 --out merged',
  );
  stdout.writeln('  cockpit init --dry-run');
  stdout.writeln('  cockpit doctor');
  stdout.writeln('  cockpit case list');
  stdout.writeln('  cockpit_mcp');
  stdout.writeln('');
  stdout.writeln(
    'This example can also proxy arguments into CockpitCommandRunner:',
  );
  stdout.writeln('  dart run example/main.dart daemon status');
}
