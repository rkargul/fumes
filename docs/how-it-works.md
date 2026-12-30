# How it works

What Fumes does for each provider, and how it behaves when things go wrong.
For where each provider's numbers come from and the risks involved, see
[provider research](provider-research.md).

## Providers

Each provider works on its own. None is required.

### GitHub Copilot

Settings, then **Import from GitHub CLI**. This reuses the token `gh` already
holds, which was verified to work against the Copilot quota endpoint. If you do
not use the GitHub CLI, run `gh auth login` first, or choose **Use a Personal
Access Token** and paste one with the `read:user` scope. Either way the token is
stored in your Keychain, Settings names which kind is in use, and a token GitHub
does not accept is removed again rather than left behind.

Quota comes from an endpoint GitHub does not document. Fumes identifies itself
honestly as Fumes rather than as an editor, reads only your own quota with your
own token, and does so a few times an hour. The same figures are available
through the documented Copilot SDK. GitHub's terms carry nothing like
Anthropic's explicit reservation of OAuth sign-in, which is why this is a note
here rather than the warning Claude gets below.

Shows AI credits, chat, and code completions, using whichever terminology your
plan actually uses. Quotas your plan does not meter show as **Unlimited** rather
than as a full or empty bar.

### Claude

Settings, then **Connect Claude**. Fumes does not use your Claude login: it reads
no Keychain item and makes no request to Anthropic. It uses Claude Code's
documented status line instead. Claude Code runs a command you configure and
passes it JSON on stdin, which, on Pro, Max and Ultra plans and after the first
reply in a session, includes `rate_limits.five_hour` and `rate_limits.seven_day`
(`used_percentage` and `resets_at`).

**What connecting changes.** A sheet shows the exact `statusLine` JSON first.
Pressing the button then:

1. copies `~/.claude/settings.json` to `settings.json.fumes-backup-<time>` (the
   three newest are kept);
2. writes the bridge script to `Application Support/Fumes/bridge/`, owner only;
3. merges only the `statusLine` key into `settings.json`, keeping every other
   key, though the file may be re-indented and its keys re-ordered. A settings
   file that is not valid JSON is refused and left alone. The write is skipped
   and retried once if the file changed while Fumes was preparing it, then
   refused, so a concurrent write by Claude Code is never overwritten.

If you already had a status line command, it is remembered and run by the bridge
after it saves the limits, with the same stdin; its output and exit code pass
through unchanged. Its `padding` and `refreshInterval` are kept. With none, the
bridge prints nothing. A command that only runs the bridge itself is not saved,
one that leads back to it some other way is not run a second time, and a command
still running after 10 seconds is stopped. Fumes will not reconnect over a
status line that calls its script while it holds an earlier command. The bridge always exits 0 on its own failures, so it can
never break your status line.

**What the bridge stores.** Only the two percentages and two reset times, plus
when they arrived, in `Application Support/Fumes/claude-limits.json` (mode 0600).
Each value is extracted on its own, checked as a plain number and written with
`printf`, so nothing else from Claude Code (working directory, transcript path,
session id, cost) can reach the disk. A payload without `rate_limits` leaves the
previous reading alone. Every open session reports the figures of its own last
reply, so an older one never replaces a newer one: a window that has already
reset is never stored over one that has not, and within one window the higher
percentage wins. After switching account the new account's figures take over with
its first reply. If your limits went down within the same window, for example
after changing plan, disconnect and connect Claude to start afresh.

**What you see.** The popover shows when the figures last changed, and says they
update only while Claude Code is in use. They are never dimmed for age. Once the
5-hour session's `resets_at` has passed it reads 0%, and the popover says no newer
figures have arrived; use of the same limit on claude.ai or another computer does
not show until Claude Code reports again. A weekly window that has passed is no
longer shown. Before the
first reading (or on a Free plan) Claude shows "waiting for Claude Code's first
reading". If another tool replaces your status line, Settings says so and offers
to reconnect, keeping the new one running; it is never overwritten silently.

**Disconnecting** restores your original status line (or removes Fumes') and
deletes the reading and the script (the script stays if your status line still
calls it through a wrapper). If another tool has replaced the status line,
your settings are not touched. If the settings file can no longer be parsed,
Fumes keeps the script in place and tells you. If Fumes' record of the previous
status line is missing or damaged, it restores from the saved command; with no
saved command it changes nothing and tells you. Copies of a saved command or
record that gets overwritten or cannot be read are kept in
`Application Support/Fumes/status-line-backups/`. Clearing the cache or resetting
display settings never removes the script; deleting Fumes' data folder by hand
can break your status line, which is why Fumes re-creates a missing script on
launch while settings still point at it.

Earlier versions read Claude Code's OAuth token and, for a while, kept a copy in a
Keychain item, `com.fumes.claude-token`. Fumes tries to delete that copy at
launch without asking macOS for anything; if macOS would show a permission
dialog, Settings, Privacy offers **Remove Old Claude Token** instead. Fumes never
reads Claude Code's own Keychain items any more.

See the [note in the README](../README.md#claude).

Shows the 5-hour session window and the weekly window across all models. Claude
Code's status line has no model-specific windows.

### Codex

Settings, then **Connect Codex**. Requires the [Codex CLI](https://github.com/openai/codex)
installed through Homebrew or npm and signed in with ChatGPT (`codex login`).
Fumes looks in the Homebrew folders and in the ChatGPT app. If yours is somewhere
else, for example through nvm, fnm or volta, use **Choose Location…** in Settings,
Providers. The same works for `gh`. Only a program that nobody but you or the
system can change is accepted.

Fumes starts `codex app-server`, the interface Codex provides for editor
integrations, and asks it for your rate limits. Codex keeps its own sign-in and
refreshes it itself, so Fumes never reads a Codex credential and there is no
Keychain prompt. The protocol is marked experimental by Codex, so a Codex update
could change it; see [provider research](provider-research.md).

Shows each window Codex reports, named by its length (a 5-hour session, weekly,
or a 30-day window on Go), model specific limits when your plan has them, your
plan, your credits balance when you have credits, and how many free limit
resets are available and when the next one expires.

## Behavior

**Refreshing.** Every five minutes by default, plus when you open the popover,
press Refresh, wake the Mac, or regain network. Overlapping triggers are
coalesced into one request per provider. Codex is not polled more than once per
300 seconds regardless of your setting, because each read launches a process.
Claude's refresh is a local file read. Fumes watches that file and shows new
figures as soon as Claude Code sends them, also when refreshing is set to Manual. If a provider does rate limit us, it is left alone for as long as it
asks, rather than being polled straight back into the limit. Pressing Refresh
respects that too: nothing is sent, and the popover says how long is left
(`Rate limited. Next try in 4m.`). Connecting GitHub Copilot with a different
token ends that wait, since it belonged to the previous one; connecting with the
same token again does not. Refresh does skip the usual minimum interval,
and the shorter pause after a provider was unreachable, since you asked and you
are watching. Waking the Mac or regaining network also clears that shorter
pause, because the failure behind it was usually the Mac being offline.
Connecting a provider sends one request, and its answer is what you see first.

**Stuck.** A provider that stops answering cannot hold up the others: each
refreshes on its own, and the schedule moves on without waiting for any of
them. A request still running after 60 seconds is abandoned and reported as
unreachable, so pressing Refresh starts a fresh one rather than waiting on the
stuck one forever (five minutes when a Keychain dialog may be on screen, so
reading it is not mistaken for a hang). The command line tools Fumes runs (`gh`
and `codex app-server`) are stopped at their own timeout, along with anything
they started in their process group, even when something they started keeps
their output open.

**Refused.** If a provider answers 403, refusing this app outright, Fumes stops
asking it: no scheduled, popover, wake, or network updates until you press
Retry or Refresh, since polling into a refusal is the worst possible response.
The popover says so. A GitHub 403 that is really a rate limit is treated as one.

**Offline.** The last known values stay on screen, marked stale, with an
`Offline` note. Losing your numbers because one request failed would be worse
than showing numbers from ten minutes ago.

**Failures are per provider.** If Claude breaks, Copilot keeps working:

```
C —     CP 21%
```

**Menu bar states.** `32%` normal, red when critical, `—` when the last
update failed, `?` when not connected, `…` while first loading, each preceded by
the provider's icon (shown as `C` and `CP` above). The icon is tinted by
provider: orange for Claude, purple for GitHub Copilot, green for Codex. Icons
are generic system symbols, not the providers' logos.

**Menu bar customization.** Settings has a Menu Bar tab with a live preview:

- Which windows to report: whichever is closest to running out, the 5-hour
  session, the weekly quota, or both. Both is the only way to watch a session
  and a weekly quota at once without opening the popover.
- How both are arranged, stacked or side by side. Stacked puts Claude's 5-hour
  session above its weekly quota; side by side keeps the pair on one line under
  a single icon. A provider reporting one window shows just that one, rather than
  getting a blank line or a placeholder below it.
- Used or remaining. Severity still follows what has been spent, so a menu bar
  counting down from 100 turns red on the way out.
- Text size, provider icons, percent sign, time until reset, and whether high
  usage is colored at all.
- An optional app symbol before the figures, off by default because it costs
  width. One symbol cannot take a per-provider color, so it follows the worst
  severity shown (it can over-warn, never under-warn) and dims only when every
  shown provider has gone stale.
- What the popover reports, used or remaining, asked separately from the menu
  bar: the bar is a glance and the panel is a read.

**Popover bars.** Each quota's bar is filled in its provider's own color, so a
row reads as Claude or Copilot before any of its words do. It turns amber, then
red, at your notification thresholds. Amber rather than orange because Claude's
clay orange would otherwise have made a healthy bar and a warning one the same
bar.

**Notifications.** Optional, at 50%, 75% and 90% used. Each threshold fires once
per usage window and becomes eligible again when that window resets, so polling
never re-notifies you. A reset time that wobbles between polls (providers report
it with seconds or microseconds of jitter) still counts as the same window: reset
times within 15 minutes of each other match.

**Figures.** Every percentage is a whole number rounded the same way in the menu
bar, the popover and notifications, and color and alerts follow the number you
see: 89.6% reads 90%, is red, and notifies at 90%. Halves round up, but 100% used
is only shown once the provider reports the quota spent, and 0% only when nothing
is used, so 99.6% reads 99% and one request of 300 reads 1%. Remaining is always
100 minus the used figure. Reset countdowns round up to the minute, so the last
minute before the hour reads `1h`, never `60m`.

## Upgrading from an older build

Upgrading from a build that predates the rename? Preferences and the usage cache
migrate automatically on first launch. The stored GitHub token does not, on
purpose: re-importing from the GitHub CLI is one click and avoids a Keychain
prompt.

Upgrading from a build that read Claude Code's sign-in: Claude stays enabled but
shows **Claude needs to be set up again** until you connect it through the status
line (Settings, Providers). Numbers cached from the old source are cleared, no
Keychain item is read, and a leftover copy of the token is removed as described
under Claude above.
