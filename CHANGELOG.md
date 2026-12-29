# Changelog

## Unreleased · public source preparation

- Added the Flutter client and optional relay to the existing release repository. Retained existing release tags and verification keys.
- Made deployment origins configurable and local account creation available without publisher infrastructure.
- Routed optional GIF search through the worker, with server-side credentials and limits.
- Removed automatic debug signing from Android release builds. Restricted desktop diagnostic commands to explicit test builds.
- Extended attachment name checks for Windows device names and Unicode controls.
- Added reproducible test setup, Git index checks, dependency checks and CI.

For previously distributed packages, see [GitHub Releases](https://github.com/definatlynotrayyan-byte/loopchat-releases/releases). This source import does not publish new installers.
