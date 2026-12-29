<p align="center">
  <img src="Fumes/Assets.xcassets/AppIcon.appiconset/icon_128x128@2x.png" width="112" alt="">
</p>

<h1 align="center">Fumes</h1>

<p align="center">
  <em>Running on fumes.</em><br>
  How much of your Claude, GitHub Copilot and Codex allowance is left, right in the macOS menu bar.
</p>

<p align="center">
  <a href="https://github.com/rkargul/fumes/actions/workflows/ci.yml"><img src="https://github.com/rkargul/fumes/actions/workflows/ci.yml/badge.svg" alt="CI"></a>
  <img src="https://img.shields.io/badge/macOS-14%2B-black?logo=apple" alt="macOS 14+">
  <img src="https://img.shields.io/badge/Swift-6-F05138?logo=swift&logoColor=white" alt="Swift 6">
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-blue" alt="MIT License"></a>
</p>

<p align="center">
  <img src="docs/images/popover.png" width="346" alt="The Fumes popover, showing Claude's 5-hour session and weekly usage with reset times, and tabs for Copilot and Codex">
</p>

## Features

- **Glanceable.** Each provider's figure sits in the menu bar in its own color, and turns red when a quota is nearly gone.
- **Detail on click.** Every quota window, how much is used or left, when it resets, and whether you are on pace to run out early.
- **Notifications.** At 50%, 75% or 90% used, once per window, never repeated by polling.
- **Yours to arrange.** Which windows to show, stacked or side by side, used or remaining, text size, with a live preview.
- **Resilient.** Offline or failing providers keep their last numbers, marked stale. One provider breaking never affects another.
- **Private.** No server, no account, no analytics, no telemetry.

## Supported providers

| Provider | Shows | Connects through | |
|---|---|---|---|
| **Claude** | 5-hour session and weekly windows | Claude Code's status line (Pro, Max, Ultra) | Documented, [read first](#claude) |
| **GitHub Copilot** | AI credits, chat, code completions | Your GitHub CLI (`gh`) sign-in | Undocumented endpoint |
| **Codex** | Session, weekly or 30-day windows, credits, limit resets | Your Codex CLI (`codex app-server`) | Official, experimental |

Each provider is optional and works on its own.

## Install

Requires macOS 14 or newer and Xcode 16 or newer.

```bash
git clone https://github.com/rkargul/fumes.git
cd fumes
make install        # builds and copies Fumes.app to /Applications
```

Then connect providers from the welcome window, or later from **Settings**:

- **GitHub Copilot:** *Import from GitHub CLI*. Run `gh auth login` first if needed.
- **Codex:** *Connect Codex*. Needs the [Codex CLI](https://github.com/openai/codex), signed in with `codex login`.
- **Claude:** *Connect Claude*. Needs Claude Code on a Pro, Max or Ultra plan. It changes one setting in Claude Code, so read the note below first.

### Claude

> [!IMPORTANT]
> **Fumes does not use your Claude login.** Anthropic's [terms](https://code.claude.com/docs/en/legal-and-compliance)
> say developers "may not collect, store, or intermediate Claude.ai credentials or
> session tokens", so Fumes never reads Claude Code's sign-in from the Keychain and
> never calls Anthropic. Instead, Claude Code itself passes your limits to its
> [status line](https://code.claude.com/docs/en/statusline), a documented feature.
>
> **Connect Claude edits your `~/.claude/settings.json`.** After showing you the
> exact change, Fumes points the `statusLine` setting at a small script in its own
> folder. The script saves only your 5-hour and weekly percentages and reset times,
> and keeps running any status line you already had, unchanged. A backup of the
> settings file is saved first, and *Disconnect* puts everything back. Nothing is
> changed until you press the button.
>
> **What to expect.** Figures update only while Claude Code is in use, and the
> popover says how old they are. Claude Code only provides them on Pro, Max and
> Ultra plans, after its first reply in a session. Once the 5-hour session has
> reset it reads 0% until Claude Code reports again, so use of the same limit on
> claude.ai or another computer does not show until then.
>
> **Fumes is source only.** There is no download: you build it yourself, for your own
> account, and choose to connect it. See [provider research](docs/provider-research.md)
> for the reasoning.

## Privacy

- **Credentials stay on your Mac**, in the Keychain or in memory. Fumes holds no Claude credential at all.
- **Requests go straight to the provider**, to GitHub, or to OpenAI through your own Codex CLI, and say they come from Fumes. Claude is read from a local file and involves no request.
- **Nothing else.** No server of ours, no analytics, no crash reporting.

## Documentation

| | |
|---|---|
| [How it works](docs/how-it-works.md) | Refreshing, rate limits, offline behavior, figures and rounding, notifications |
| [Architecture](docs/architecture.md) | Data flow, code layout, building, testing, releasing |
| [Provider research](docs/provider-research.md) | Where each provider's numbers come from, what is official, and the risks |
| [Performance](docs/performance.md) | Measured CPU, memory, startup and network figures |
| [Contributing](CONTRIBUTING.md) · [Security](SECURITY.md) | How to help, and how to report a vulnerability privately |

## Disclaimer

Fumes is an independent project, not affiliated with, endorsed or sponsored by
Anthropic, GitHub, Microsoft or OpenAI. Claude and Anthropic are trademarks of
Anthropic, PBC; GitHub and GitHub Copilot of GitHub, Inc.; Codex, ChatGPT and
OpenAI of OpenAI. They are named only to identify the services Fumes reads your
own usage from, and none of their logos are included. You remain responsible for
following each provider's terms. Some endpoints Fumes reads are undocumented and
may change or disappear at any time.

## License

[MIT](LICENSE). Provided as is, without warranty.
