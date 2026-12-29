# Security policy

Report vulnerabilities through [GitHub private vulnerability reporting](https://github.com/definatlynotrayyan-byte/loopchat-releases/security/advisories/new) if available. If GitHub doesn't offer private reporting, open an issue titled “Private security contact requested” with no vulnerability details. Wait for the maintainer to arrange a private channel.

Include the affected version or commit, platform, impact, minimal reproduction using disposable data and any suggested fix. Never send live tokens, signing keys, account exports, raw logs, or private conversations. Please coordinate disclosure and avoid testing against other users or production services.

Security fixes target the current main branch and maintained release packages. Historical artifacts may contain old service configuration. Prefer current supported builds. The open source tree and CI checks do not establish the security of historical packages or provide an independent security audit.

## Maintainer checks

Keep release signing keys, push credentials and provider secrets outside the repository and client builds. If a credential leaks, revoke or rotate it with the provider, update the relevant deployment, review usage and assess historical artifacts. Editing the current source cannot revoke copies. Review staged content, locked dependencies, native artifacts, update identity, minimum versions and signed metadata before publishing. The scanner detects common patterns and high-risk paths and can miss unknown formats. The OSV check covers hosted Dart packages and directly versioned Maven coordinates. It does not enumerate all native or transitive components.
