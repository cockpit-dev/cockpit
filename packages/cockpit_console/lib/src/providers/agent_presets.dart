import 'package:acpd/acpd.dart';

/// Built-in presets for known ACP-compatible agents.
///
/// Commands and URLs sourced from the official ACP agents page:
/// https://agentclientprotocol.com/get-started/agents
final class AgentPreset {
  const AgentPreset({
    required this.id,
    required this.name,
    required this.command,
    this.args = const [],
    this.description = '',
    this.icon = 'bot',
    this.docsUrl = '',
  });

  final String id;
  final String name;
  final String command;
  final List<String> args;
  final String description;
  final String icon;
  final String docsUrl;
}

/// All known ACP-compatible agents.
///
/// Links are the exact URLs from agentclientprotocol.com/get-started/agents.
/// Commands are verified from each linked page's ACP quick-start section.
const List<AgentPreset> agentPresets = <AgentPreset>[
  AgentPreset(
    id: 'omp',
    name: 'Oh My Pi',
    command: 'omp',
    args: ['acp'],
    description: 'Oh My Pi agent',
    icon: 'brain',
    docsUrl: 'https://agentclientprotocol.com/get-started/agents',
  ),
  AgentPreset(
    id: 'claude',
    name: 'Claude Code',
    command: 'claude-agent-acp',
    description: 'Anthropic Claude agent (via Zed SDK adapter)',
    icon: 'sparkles',
    docsUrl: 'https://github.com/zed-industries/claude-agent-acp',
  ),
  AgentPreset(
    id: 'cursor',
    name: 'Cursor',
    command: 'agent',
    args: ['acp'],
    description: 'Cursor IDE CLI agent',
    icon: 'mouse-pointer-click',
    docsUrl: 'https://cursor.com/docs/cli/acp',
  ),
  AgentPreset(
    id: 'goose',
    name: 'Goose',
    command: 'goose',
    args: ['acp'],
    description: 'Block Goose AI agent',
    icon: 'bird',
    docsUrl: 'https://block.github.io/goose/docs/guides/acp-clients',
  ),
  AgentPreset(
    id: 'kiro',
    name: 'Kiro',
    command: 'kiro-cli',
    args: ['acp'],
    description: 'AWS Kiro spec-driven agent',
    icon: 'rocket',
    docsUrl: 'https://kiro.dev/docs/cli/acp/',
  ),
  AgentPreset(
    id: 'gemini',
    name: 'Gemini CLI',
    command: 'gemini',
    args: ['--experimental-acp'],
    description: 'Google Gemini coding agent',
    icon: 'gem',
    docsUrl: 'https://github.com/google-gemini/gemini-cli',
  ),
  AgentPreset(
    id: 'codex',
    name: 'Codex CLI',
    command: 'codex-acp',
    description: 'OpenAI Codex CLI (via Zed adapter)',
    icon: 'terminal',
    docsUrl: 'https://github.com/zed-industries/codex-acp',
  ),
  AgentPreset(
    id: 'copilot',
    name: 'GitHub Copilot',
    command: 'copilot',
    args: ['--acp'],
    description: 'GitHub Copilot CLI (public preview)',
    icon: 'github',
    docsUrl: 'https://github.com/features/copilot',
  ),
  AgentPreset(
    id: 'cline',
    name: 'Cline',
    command: 'cline',
    args: ['--acp'],
    description: 'Cline open-source agent',
    icon: 'code',
    docsUrl: 'https://cline.bot/',
  ),
  AgentPreset(
    id: 'pi',
    name: 'Pi',
    command: 'pi-acp',
    description: 'Pi coding agent (via pi-acp adapter)',
    icon: 'pi',
    docsUrl:
        'https://github.com/badlogic/pi-mono/tree/main/packages/coding-agent',
  ),
  AgentPreset(
    id: 'opencode',
    name: 'OpenCode',
    command: 'opencode',
    args: ['acp'],
    description: 'SST OpenCode agent',
    icon: 'braces',
    docsUrl: 'https://github.com/sst/opencode',
  ),
  AgentPreset(
    id: 'openhands',
    name: 'OpenHands',
    command: 'openhands',
    args: ['acp'],
    description: 'OpenHands AI agent',
    icon: 'hand',
    docsUrl: 'https://docs.openhands.dev/openhands/usage/run-openhands/acp',
  ),
  AgentPreset(
    id: 'augment',
    name: 'Augment Code',
    command: 'auggie',
    args: ['--acp'],
    description: 'Augment Code CLI agent',
    icon: 'zap',
    docsUrl: 'https://docs.augmentcode.com/cli/acp',
  ),
  AgentPreset(
    id: 'kimi',
    name: 'Kimi CLI',
    command: 'kimi',
    args: ['acp'],
    description: 'Moonshot Kimi CLI agent',
    icon: 'moon',
    docsUrl: 'https://github.com/MoonshotAI/kimi-cli',
  ),
  AgentPreset(
    id: 'qwen',
    name: 'Qwen Code',
    command: 'qwen',
    args: ['--acp'],
    description: 'Alibaba Qwen Code agent',
    icon: 'cpu',
    docsUrl: 'https://github.com/QwenLM/qwen-code',
  ),
  AgentPreset(
    id: 'factory',
    name: 'Factory Droid',
    command: 'droid',
    args: ['exec', '--output-format', 'acp'],
    description: 'Factory.ai Droid agent',
    icon: 'factory',
    docsUrl: 'https://factory.ai/',
  ),
  AgentPreset(
    id: 'mistral',
    name: 'Mistral Vibe',
    command: 'vibe-acp',
    description: 'Mistral AI Vibe agent',
    icon: 'wind',
    docsUrl: 'https://github.com/mistralai/mistral-vibe',
  ),
  AgentPreset(
    id: 'blackbox',
    name: 'Blackbox AI',
    command: 'blackbox',
    args: ['--experimental-acp'],
    description: 'Blackbox AI CLI agent',
    icon: 'box',
    docsUrl: 'https://docs.blackbox.ai/features/blackbox-cli/introduction',
  ),
];

/// Finds a preset by ID.
AgentPreset? findAgentPreset(String? id) {
  if (id == null) return null;
  for (final preset in agentPresets) {
    if (preset.id == id) return preset;
  }
  return null;
}

/// Canonical MCP server name used when auto-attaching Cockpit tools to an ACP
/// session.
const String cockpitMcpServerName = 'cockpit';

/// Builds the stdio MCP server descriptor that connects an ACP agent to
/// `cockpit serve-mcp`.
McpServerStdio buildCockpitMcpServer({
  String command = 'cockpit',
  List<String> args = const <String>['serve-mcp'],
}) => McpServerStdio(name: cockpitMcpServerName, command: command, args: args);

/// Returns [servers] with the built-in Cockpit MCP server attached once when
/// [enabled] is true, or omitted when false. Existing custom entries with other
/// names are preserved intact.
List<McpServer> withCockpitMcpServer(
  List<McpServer> servers, {
  required bool enabled,
}) {
  final withoutCockpit = servers
      .where((server) => server.name != cockpitMcpServerName)
      .toList(growable: true);
  if (!enabled) return List<McpServer>.unmodifiable(withoutCockpit);
  final existing = servers
      .where((server) => server.name == cockpitMcpServerName)
      .firstOrNull;
  return List<McpServer>.unmodifiable(<McpServer>[
    existing ?? buildCockpitMcpServer(),
    ...withoutCockpit,
  ]);
}
