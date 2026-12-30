/// Upper bound for a world name, in characters.
const int cockpitWorldNameMaximumLength = 64;

/// Upper bound for one encoded world document (excluding external assets), in
/// UTF-8 bytes.
///
/// The in-app bridge rejects request bodies above 1 MiB, so a world document
/// stays comfortably below that ceiling.
const int cockpitWorldMaximumBytes = 512 * 1024;

/// Upper bound for the number of rules per transport layer in one world.
const int cockpitWorldRuleMaximumCount = 128;

/// Upper bound for one inline HTTP body, JSON payload, SSE event data, or WS
/// frame payload, in UTF-8 bytes.
const int cockpitWorldInlineBodyMaximumBytes = 128 * 1024;

/// Upper bound for one external binary asset, in bytes (8 MiB).
const int cockpitWorldAssetMaximumBytes = 8 * 1024 * 1024;

/// Upper bound for the combined size of all assets in one world, in bytes
/// (32 MiB).
const int cockpitWorldAssetsTotalMaximumBytes = 32 * 1024 * 1024;

/// Upper bound for the delay one rule, SSE event, WS frame, or channel event
/// may add, in milliseconds.
const int cockpitWorldDelayMaximumMs = 60000;

/// Upper bound for scripted SSE events, WS frames, or channel events per rule.
const int cockpitWorldEventMaximumCount = 256;

/// Upper bound for fixtures declared in one world.
const int cockpitWorldFixtureMaximumCount = 64;
