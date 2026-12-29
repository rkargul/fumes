# Contributing

Thanks for helping. Issues and pull requests are welcome.

## Building and testing

```bash
open Fumes.xcodeproj        # or ./scripts/build.sh
cd FumesCore && swift test  # unit tests, no credentials or network needed
```

CI runs the unit tests and a Release build on every pull request. Please keep
both passing and add tests for behavior you change.

## Ground rules

These keep the project safe to publish and to use. Pull requests that break
them will not be merged.

- **Identify honestly.** Requests to providers identify as Fumes
  (`ClientIdentity.userAgent`). Do not impersonate Claude Code, an editor, or
  any other official client, even if it would avoid a rate limit.
- **No third-party logos or brand assets.** Providers are shown with generic
  system symbols. Do not add logos, wordmarks, or other artwork you do not hold
  the rights to license under MIT.
- **Credentials stay local.** Credentials live only in the Keychain or in memory,
  go only to the provider they belong to, and never appear in logs (use
  `Log.redact`), files, preferences, or process arguments.
- **No telemetry.** No analytics, crash reporting, or servers of our own.
- **No new Keychain dialogs.** A permission prompt may only follow an explicit
  user action (see `KeychainAccessing`).
- **Undocumented endpoints stay contained.** Each provider's undocumented
  dependency lives in one client type; document any new one, and its risks, in
  [docs/provider-research.md](docs/provider-research.md).

## License

By contributing, you agree that your contributions are licensed under the
[MIT License](LICENSE).
