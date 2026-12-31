# Contributing to AgentPulse

A useful bug report includes the macOS version, provider version, steps to reproduce and expected vs. actual status. Use the demo or fictional session names in screenshots. Remove personal paths, account identifiers, machine names, pairing files, SSH settings and authentication material. Never post private credentials or sensitive security reports in public issues.

For a new agent integration, prefer supported read-only metadata. Describe where status and timing come from, how the integration handles missing data and how it avoids duplicate sessions. Include fixtures with synthetic data for transitions, completion, missing timestamps and expiry. Keep monitoring separate from actions that open a conversation.

Run `swift test` for Mac changes and `npm ci --ignore-scripts && npm test` in `collector/` for changes to collectors. Check relevant setup and dashboard states in light and dark mode. Public builds and tests should work without a hosted account or distribution keys.
