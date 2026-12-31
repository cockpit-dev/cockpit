/// Cockpit Console - desktop GUI client for Cockpit E2E automation.
///
/// Provides a desktop interface for projects, targets, concurrent live
/// development sessions, LON / JSON / YAML tests, durable runs, advertised
/// operations, and ACP assistants. Uses hooks_riverpod for state management
/// and hive_ce for persistent preferences.
library;

export 'src/cockpit_console_app.dart';
export 'src/providers/agent_presets.dart';
export 'src/providers/core_providers.dart';
export 'src/providers/data_providers.dart';
export 'src/providers/preferences_store.dart';
export 'src/theme/console_colors.dart';
export 'src/theme/console_palette.dart';
export 'src/theme/console_theme.dart';
export 'src/ui/navigation/console_nav.dart';
