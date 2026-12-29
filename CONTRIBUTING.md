# Contributing

Use a branch from main and keep changes focused. Explain the issue, behavior change and tests in your pull request. Use synthetic accounts. Keep private messages, provider data, device details and signing material out of reports and screenshots. Follow [SECURITY.md](SECURITY.md) for sensitive reports.

## Reproduce the checks

Install [build prerequisites](docs/BUILD.md), Node.js 24 and Python 3.12. From the root, create the ignored directories `.tools` and `reports`. In a fresh checkout, run the following. The identity generator creates disposable local keys for both test suites. Never commit its output.

```sh
cd app
flutter pub get --enforce-lockfile
dart tool/generate_directory_test_identities.dart ../.tools/directory-test-identities.json
flutter analyze --no-pub
flutter test --no-pub --concurrency=2
cd ..
node --test relay/*.test.mjs
python scripts/check_dependencies.py
python scripts/check_public.py
```

The dependency check sends public package names and versions to OSV. The source check reads staged Git objects. Run it after staging your changes. Review the complete diff as well. Tests requiring live services, previously signed artifacts or hardware are separate from ordinary automated coverage. Avoid live accounts. Desktop diagnostics require the explicit LOOPCHAT_TEST_TOOLS build flag and are meant for isolated test environments only.

Changes to authentication, encryption, file handling or update trust should include rejection tests. Keep existing message formats and stored accounts compatible or document a migration. Respect third-party licenses and include notices for new dependencies.
