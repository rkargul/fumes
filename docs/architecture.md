# Architecture

## Data flow

```mermaid
flowchart LR
    subgraph App["Fumes (app target)"]
        MB["Menu bar item"]
        PO["Popover"]
        ST["Settings"]
    end
    subgraph Core["FumesCore (Swift package)"]
        UM["UsageManager"]
        RC["RefreshCoordinator"]
        UC[("UsageCache")]
        TT["ThresholdTracker"]
        CP["ClaudeProvider"]
        GP["GitHubCopilotProvider"]
        XP["CodexProvider"]
    end
    MB & PO & ST --> UM
    UM --> RC
    UM --> UC
    UM --> TT
    RC --> CP & GP & XP
    CP -. reads .-> SF[("claude-limits.json<br>(4 numbers)")]
    BR["bridge script"] -- writes --> SF
    CC["Claude Code<br>(status line)"] -- "rate_limits on stdin" --> BR
    GP -. reads .-> KC2[("Keychain:<br>Fumes' item")]
    GP -- HTTPS --> G["api.github.com"]
    XP -- "JSON-RPC over stdio" --> CX["codex app-server"]
    CX --> O["OpenAI"]
```

Every refresh trigger (timer, popover, wake, network, Refresh) goes through
`RefreshCoordinator`, which coalesces, throttles and backs off per provider.
Views only ever see `UsageManager`'s normalized state, never a provider or a
credential.

## Code layout

```
FumesCore/          Swift package. No AppKit. This is where the tests live.
  Usage/              Normalized models, manager, cache, formatting
  Providers/          Protocol, registry, errors
    Claude/           Status line bridge, snapshot, settings.json connector
    GitHubCopilot/    Authenticator, usage client, wire models
    Codex/            App-server client, wire models
  Authentication/     Keychain access
  Networking/         HTTP client, network monitor
  Notifications/      Threshold decisions
  Support/            Logging, dates, subprocesses, client identity, migration

Fumes/           Xcode app target. Menu bar, popover, settings, first run.
```

The UI only ever sees normalized `UsageLimit` values. It cannot reach a provider
or a credential. Each provider's undocumented dependency is confined to a single
client type, so an API change has one place to be fixed.

`UsageLimit.percentage` is optional and stays nil when a provider does not report
one. The app says what the provider exposes rather than inventing a number, and
never presents a percentage as a token count.

Menu bar uses `NSStatusItem` and `NSPopover` rather than `MenuBarExtra`, for
control over dismissal, sizing, and a variable-width label. Digits are
monospaced so the item does not twitch as numbers change. A status item button
draws one line only, so stacked rows go through a small custom view; it draws
rather than caching an image, which is what keeps the colors right when the
menu bar switches between light and dark. That view lays its rows out by their
cap height rather than their line height, so the gap between two lines is space
you can see instead of slack being clawed back out of a line box.

Every menu bar choice is bundled into one `MenuBarStyle`, and both the status
item and the settings preview render from the same `menuBarRows` call, so a
preview that disagrees with the real thing is a bug rather than a possibility.

## Building

Everything is called Fumes: the repo, the app, the target, the package, and the
bundle identifier `com.fumes.app`. It was briefly split across three names
during development and has been consolidated.

```bash
open Fumes.xcodeproj           # then press Run
./scripts/build.sh             # produces build/Fumes.app
./scripts/package.sh           # adds build/Fumes.zip and .dmg
make install                   # builds, quits Fumes, replaces /Applications/Fumes.app, relaunches
```

The app icon is generated rather than hand-drawn, so its shape lives in code and
every size is redrawn from it instead of being downsampled. The output is
committed, so this only needs running after changing the shape:

```bash
swift scripts/make-icon.swift  # rewrites Fumes/Assets.xcassets/AppIcon.appiconset
```

## Testing

```bash
cd FumesCore && swift test
```

Unit tests only, no credentials and no network required. They cover
normalization boundaries, missing and malformed provider data, reset and
daylight-saving maths, notification threshold rules, authentication states, HTTP
status mapping, refresh coalescing, backoff and deadlines, subprocess timeouts,
cache and preference decoding
across shape changes, and what the menu bar and popover render for each provider
state. Decoding runs against payloads captured from live accounts.

Opt-in integration tests hit the real providers with whatever credentials this
Mac has:

```bash
cd FumesCore
FUMES_INTEGRATION=1 swift test --filter IntegrationTests
```

Claude has no integration test: it reads a local file written by Claude Code's
status line, and its tests use temp files only. They never touch the real
`~/.claude/settings.json`.

## Releasing

`scripts/build.sh` ad hoc signs by default. For distribution set `DEVELOPER_ID`
to a real Developer ID Application identity, and `NOTARY_PROFILE` to a
`notarytool` keychain profile to notarise. Neither is faked when absent:
`package.sh` says plainly when a build is not notarised.
