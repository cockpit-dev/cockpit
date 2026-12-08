/// Upper bound for one encoded mock scenario, in UTF-8 bytes.
///
/// The in-app bridge rejects request bodies above 1 MiB, so a scenario has to
/// stay well below that to be deliverable through `mock.apply`.
const int cockpitMockScenarioMaximumBytes = 512 * 1024;

/// Upper bound for one encoded mock response body, in UTF-8 bytes.
const int cockpitMockBodyMaximumBytes = 128 * 1024;

/// Upper bound for the number of rules one mock scenario may declare.
const int cockpitMockRuleMaximumCount = 64;

/// Upper bound for the delay one mock rule may add, in milliseconds.
const int cockpitMockDelayMaximumMs = 60000;
