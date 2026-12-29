# Performance

Figures in tables were measured on the development machine, not estimated.
Anything derived from the code rather than measured says so.

**Environment**

| | |
|---|---|
| Machine | Apple Silicon (arm64) |
| macOS | 26.6.1 (build 25G76) |
| Toolchain | Xcode 26.6, Swift 6.3.3 |
| Build | Debug, ad hoc signed |
| Providers connected | GitHub Copilot |

Debug figures are reported because that is what was measured. Release builds
use whole-module optimization and will not be worse.

Only GitHub Copilot was connected for these measurements. Claude and Codex were
not, so nothing below measures their cost; see the end of this page.

---

## Idle CPU

Sampled with `ps -o %cpu` at ten second intervals while the app sat in the menu
bar with the popover closed.

| Sample | CPU | Resident memory |
|---|---|---|
| 1 | 0.0% | 71 MB |
| 2 | 0.0% | 71 MB |
| 3 | 0.0% | 71 MB |

**Idle CPU: 0.0%.**

This is what the architecture is designed for. With the popover closed, a
few sleeping `Task`s run in the background and nothing else wakes the app on a
timer:

- The refresh timer in `UsageManager`, which wakes once per refresh interval
  (five minutes by default, never with the interval set to Manual).
- The staleness ticker in `MenuBarController`, which wakes every 60 seconds and
  rebuilds the menu bar label, so numbers that have stopped updating visibly
  age.
- With Claude connected, one that wakes when its next usage window resets.

`NetworkMonitor` is event driven, not a timer: it runs only when the network
path changes. There is no rendering loop. The popover's top bar ticks every 5
seconds (its "Updated" text is coarse under a minute, so faster would redraw
identical text), and the tab strip and bodies tick every 30 seconds for reset
countdowns. Both exist only inside `TimelineView`s, so they stop when the
popover closes.

## Active CPU

What one refresh does, from the code:

- **Claude**: one small file read and JSON decode, plus a read of
  `~/.claude/settings.json` to check the connection. No network. Separately, the
  bridge script runs inside Claude Code's status line whenever Claude Code
  updates it: a handful of short-lived system tools (`plutil`, `awk`, `lockf`,
  `date`, `mv`), and whatever status line command you already had.
- **GitHub Copilot**: one HTTPS GET and a small JSON decode.
- **Codex**: launches a `codex app-server` process, exchanges four JSON-RPC
  messages with it over stdio, and stops it. That process makes one request to
  OpenAI itself. A read takes about a second, mostly process start-up, per
  [provider-research.md](provider-research.md). Its CPU and memory cost was not
  measured.

Each refresh ends in a status item redraw.

Measured with only Copilot connected, a refresh completes in well under a second
and does not produce a measurable sustained CPU figure at `ps` resolution. The
integration test, which performs the same provider fetch and decode outside the
app, completes in **0.4 to 1.1 seconds** end to end including process start.

## Memory footprint

**Resident: 71 to 75 MB.**

Most of this is the shared AppKit and SwiftUI framework working set rather than
anything this app allocates: the executable itself is **60 KB** and the whole
bundle is **2.3 MB**. A menu bar app that renders SwiftUI cannot get far below
this without dropping SwiftUI entirely, which would cost more in maintainability
than it saves in resident pages that are largely shared with other processes.

The app's own persistent state is one small JSON file in Application Support:
the usage cache, holding a single entry per provider.

Threads: **3**.

## Startup time

Measured from `open` to the process being visible in `pgrep`, cold each time.

| Run | Time |
|---|---|
| 1 | 169 ms |
| 2 | 133 ms |
| 3 | 142 ms |

**Typical startup: about 140 ms.** The status item appears with cached values
from the previous run, so there is no visible empty state while the first
network request is in flight.

## Network requests per hour

Derived from the code, not measured. At the default five minute interval with
all three providers connected, from the schedule alone:

| | Per hour | What each one is |
|---|---|---|
| Claude | 12 | Local file read (no network) |
| GitHub Copilot | 12 | HTTPS request to GitHub |
| Codex | 12 | `codex app-server` launch, which makes one request to OpenAI |
| **Total** | **36** | 12 requests from the app, 12 local file reads, 12 process launches |

Each provider has a floor, the shortest gap allowed between two requests that
nobody asked for: 30 seconds for Claude (a file read), 60 for Copilot, 300 for Codex. Opening the
popover, waking the Mac, and the network coming back are refresh triggers too,
so on top of the schedule they can add requests up to that floor, but never past
it. The most any provider can see from automatic triggers is therefore 120
Claude file reads, 60 Copilot requests, and 12 Codex launches per hour. That is also the
worst case for the schedule alone, with the interval set to one minute (Codex
is held to its 300 second floor even then).

Bounded by design, not by luck:

- Every trigger passes through `RefreshCoordinator`, which coalesces concurrent
  requests per provider. A test asserts that twenty simultaneous triggers
  produce exactly one request. A request still running after 60 seconds is
  abandoned (300 seconds for user-initiated reads that may show a Keychain
  prompt), so later triggers start a fresh one instead of joining it forever.
  Ticks do not pile up behind a provider that hangs: a tick that finds a request
  still in flight joins it.
- Claude's floor is 30 seconds. It reads a file, so there is no rate limit to
  respect; the figure only changes when Claude Code sends one.
- Pressing Refresh, or Retry, is the only trigger that skips the floor, because
  the user is asking. It is not throttled further, but each press is one request
  per provider at most.
- A rate limit the provider imposed (`429`, or `Retry-After`) is respected by
  every trigger, Refresh included: nothing is sent until it runs out, and a
  skipped attempt does not extend it. Only connecting GitHub Copilot with a
  different token ends it early, never the same token again.
- A provider that answers `403`, refusing this app, is paused: no scheduled,
  popover, wake, or network refreshes until the user presses Retry or Refresh.
  Zero requests per hour while paused.
- After a provider was unreachable, automatic triggers wait twice its floor
  before trying again. Waking the Mac or regaining network clears that wait,
  since the failure was most likely the Mac being offline, and is exempt from
  the floor only when the last attempt never reached the provider.
- Nothing polls while offline. `NetworkMonitor` fires one refresh on the
  transition back online, not on every path update.
- Connecting a provider sends one request, not one to verify followed by one
  to refresh.

## What was not measured

- Energy impact over a long session. Idle CPU at 0.0% makes this uninteresting,
  but it has not been profiled with Instruments.
- Release build figures. Debug was measured deliberately, as the pessimistic case.
- Anything with Claude or Codex connected: idle and active CPU, memory, and in
  particular the cost of a `codex app-server` launch on every Codex refresh.
- The request counts above, which follow from the code and its tests rather
  than from observing traffic.
- Behavior with a Claude account connected over a multi-day period, which is
  the only way to observe window rollover in the wild.

## Reproducing

```bash
# Idle CPU and memory
PID=$(pgrep -x Fumes)
ps -o %cpu=,rss= -p $PID

# Startup
killall Fumes; open -n /path/to/Fumes.app
```
