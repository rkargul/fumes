# Provider research

Investigation of how Fumes can obtain usage data for Claude, GitHub
Copilot and Codex from a local macOS application, without a third-party proxy
server.

Researched August 2026. Every claim below was checked against a primary source
where one exists. Where no primary source exists, that is stated explicitly.

---

## Summary

| | Claude | GitHub Copilot | Codex |
|---|---|---|---|
| Auth | None. Claude Code's status line hands limits to a script Fumes installs | Reuse the GitHub CLI token, or a pasted personal access token | None held. The Codex CLI signs in and refreshes itself |
| Endpoint | None. `rate_limits` in the status line's stdin JSON, saved to a local file | `api.github.com/copilot_internal/user` | `account/rateLimits/read` on `codex app-server` (JSON-RPC over stdio) |
| Official | Yes. A documented Claude Code feature | Data is documented via the Copilot SDK; this wire endpoint is not | Yes, Codex's client interface, though marked experimental |
| Gives a true percentage | Yes | Yes | Yes |
| Main risk | Data only moves while Claude Code is in use; Claude Code changing its payload | Undocumented wire endpoint that may change without notice | Experimental protocol may change between Codex releases |
| Ships as | Opt in, after showing the exact change to `~/.claude/settings.json` | Opt in, with a note but no disclosure gate | Opt in, no disclosure gate |

---

## Claude

Updated December 2026.

### Mechanism: Claude Code's status line

Claude Code documents a `statusLine` setting in `~/.claude/settings.json`:

```json
{ "statusLine": { "type": "command", "command": "~/.claude/statusline.sh", "padding": 2 } }
```

It runs that command and passes it a JSON document on stdin
([docs](https://code.claude.com/docs/en/statusline)). For claude.ai Pro, Max and
Ultra subscribers, once the session has had its first API response, the document
includes:

```json
"rate_limits": {
  "five_hour": { "used_percentage": 23.5, "resets_at": 1738425600 },
  "seven_day": { "used_percentage": 41.2, "resets_at": 1738857600 }
}
```

`used_percentage` is 0 to 100 and `resets_at` is Unix epoch seconds. Either window
may be absent, and Claude Code drops a window once its `resets_at` passes. The
command runs when a session starts, after each assistant message, after
`/compact`, when a window reaches its reset time, and optionally on a
`refreshInterval`. Its output is shown only when it exits 0.

Fumes installs a small shell script in its own Application Support folder and,
only after the user has seen the change and accepted it, points `statusLine` at
it. The script extracts the four numbers (`plutil -extract … raw`, each checked
as numeric), writes them with a received-at timestamp to a file readable only by
the user, and runs the user's previous status line command, if they had one, with
the same stdin and unchanged output. Nothing else from the payload (working
directory, transcript path, session id, cost) is ever written. Fumes reads that
file. It makes no network request for Claude and holds no Claude credential.

### Trade-offs

- **Figures move only while Claude Code is in use.** The data is as old as the
  last Claude Code message, so the popover states its age and that it updates only
  while Claude Code is in use. It is judged valid by `resets_at`, not by age:
  once the 5-hour session's reset time has passed it reads 0% until the next
  reading, and a weekly window that has passed is no longer shown.
- **Pro, Max and Ultra only.** A Free plan, or a session that has not had its first
  reply, has no `rate_limits`. Fumes shows that as "no data yet", with an
  explanation.
- **No per-model windows and no extra usage.** The status line offers the two
  windows above (and a `spend_limit` for gateway users, which Fumes ignores).
- **It edits a file that belongs to Claude Code.** Hence the explicit action, the
  preview, the backup, the refusal on invalid JSON, and detection (not
  overwriting) when someone else replaces the status line later.

### Is it official?

**Yes for the data source.** The status line and its `rate_limits` field are
documented Claude Code features, and the user runs Claude Code themselves, signed
in the normal way. Fumes never sees a credential.

**Why not Claude Code's OAuth token.** Several usage monitors read that token and
call the undocumented endpoint behind `/usage`, and an early version of Fumes did
too. It was removed. Anthropic's
[Legal and compliance](https://code.claude.com/docs/en/legal-and-compliance) page,
checked December 2026, says:

> OAuth authentication is intended exclusively for purchasers of Claude Free, Pro,
> Max, Ultra, Team, and Enterprise subscription plans and is designed to support
> ordinary use of Claude Code and other native Anthropic applications.

> Anthropic does not permit third-party developers to offer Claude.ai login into
> their own applications, or to route requests through Free, Pro, Max, or Ultra
> plan credentials on behalf of their users.

> Moreover, developers may not collect, store, or intermediate Claude.ai
> credentials or session tokens — sign-in to a Claude account must complete
> through Anthropic's own flow.

> Anthropic reserves the right to take measures to enforce these restrictions and
> may do so without prior notice.

Reading only usage is not "routing requests", but the third sentence is wider
than the first two: an app that reads Claude Code's OAuth token out of the
Keychain collects it, and an app that keeps a copy stores it. Whether or not
read-only polling would ever be enforced against, the status line removes the
question: no credential or session token is collected, stored or intermediated by
Fumes at all.

### Fallbacks that were rejected

- **Local transcripts.** `~/.claude/projects/**/*.jsonl` has per-message token
  counts, but the limit is not recorded, so no percentage can be derived without
  inventing the denominator.
- **Admin API.** Documented, but needs an Admin API key, is for Team and
  Enterprise, and reports API usage rather than subscription windows.

### Known risks

1. Claude Code may change the status line payload. Decoding is defensive: a
   missing or malformed window is dropped, and an unrecognized file reads as "no
   data yet".
2. Another tool may replace the status line. Fumes detects that, shows it, and
   offers to reconnect (chaining the new command) instead of overwriting it.
3. Fumes is source only. Each user builds it, for their own account, and chooses
   to connect it.

### Implementation

`ClaudeBridge` (the script and its install), `ClaudeSnapshot` (the file's format
and parser), `ClaudeStatusLineConnector` (the `settings.json` edit, backup,
restore and detection) and `ClaudeProvider` (maps the file to the usage model).
`ClaudeLegacyToken` removes the copy of the token earlier versions kept.

---

## GitHub Copilot

### Billing model changed in June 2026

GitHub Copilot moved to usage based billing on 1 June 2026. Plans now include a
monthly allotment of GitHub AI Credits, with consumption measured in tokens.
"Premium requests" is legacy terminology retained for pre-transition plans.

The app should therefore lead with the terminology the API actually returns for
the account in question, rather than hardcoding "premium requests".

### Authentication mechanism

The token held by the GitHub CLI, read with `gh auth token`, or a personal
access token the user pastes.

A standard `gho_` token issued to the GitHub CLI is accepted, so Fumes needs no
OAuth App of its own and never presents itself as somebody else's client.

### Endpoint

```
GET https://api.github.com/copilot_internal/user
Authorization: token <github_oauth_token>
Accept: application/json
User-Agent: Fumes/<version> (+https://github.com/rkargul/fumes)
```

Editors send `Editor-Version` and `Editor-Plugin-Version` headers, and some
response fields were observed to depend on them. Fumes does not send them: it
does not present itself as an editor, and shows what the endpoint returns to
an honestly identified client.

### What live accounts showed

Checked in August 2026:

1. **A plain `gho_` OAuth token works.** Reports that only a `ghu_` token from a
   recognized editor client ID is accepted did not hold.
2. **Organization managed seats do expose quota here**, although they are
   excluded from the user level billing REST endpoints.

### Is it official?

Mixed, and better than it first appears.

The *data* is officially exposed and documented. The Copilot SDK documents
`account.getQuota`, which "reports the authenticated user's remaining Copilot
entitlement" and returns `entitlementRequests`, `usedRequests`,
`remainingPercentage` and `resetDate`.

What is not documented is the plain HTTP endpoint behind that SDK method. The
SDK ships for TypeScript, Python, Go, .NET, Java and Rust, but not Swift, and
adopting one of those would mean embedding a foreign runtime, which the product
requirements rule out. So the app calls the wire endpoint directly.

No GitHub term was found that prohibits
you from reading your own account's quota with your own token, and the same data
is what every Copilot enabled editor displays.

### Required permissions

`read:user` for the quota endpoint.

For the documented billing REST endpoints, which are a possible secondary source:

| Endpoints | Token | Permission |
|---|---|---|
| `/users/{u}/settings/billing/*` | Fine grained PAT | `Plan: read` |
| `/organizations/{org}/settings/billing/*` | Fine grained PAT | `Administration: read` |
| Enterprise equivalents | Classic PAT only | `admin:enterprise` |

### Data available

From `quota_snapshots`, keyed by quota type, commonly `premium_interactions`,
`chat` and `completions`. Each snapshot carries entitlement, remaining,
percent remaining, an `unlimited` flag and overage information. The response
also carries top level `quota_reset_date`, `copilot_plan` and the organization
list.

`unlimited: true` must render as "Unlimited". Rendering it as 0 percent or 100
percent would be actively misleading, so the normalized model allows
`percentage` to be nil and the UI handles that case explicitly.

The documented AI credits endpoint,
`GET /users/{u}/settings/billing/ai_credit/usage`, returns consumption line
items: product, SKU, model, unit type, price per unit, gross and net quantities
and amounts. It carries no entitlement figure, so a percentage cannot be
computed from it alone. Data older than 24 months is unavailable.

### Refresh limitations

Standard GitHub API rate limits apply, which are generous relative to a five
minute refresh interval. No special handling is required beyond honoring 429
and `Retry-After`.

### Known risks

1. **Client ID acceptance.** GitHub could start accepting only tokens issued to
   recognized editor clients. The GitHub CLI's token is accepted today.
2. Organization managed Copilot licenses are not reported by user level billing
   endpoints, so those accounts need a genuine "not available" state.
3. Some accounts do not expose the endpoint at all.
4. Undocumented wire format may change, though the documented SDK surface makes
   a silent breaking change less likely.

### Possible fallback (not built)

If the quota endpoint is unavailable for an account, Fumes could use the
documented AI credits billing endpoint using a fine grained PAT with
`Plan: read`. That would show credits consumed and the billing period, with no
progress bar, because no entitlement is available to divide by.

If neither is available, which is expected for some organization managed
accounts, show an explanatory state naming the reason. Never fabricate a
percentage.

### Recommended implementation

CLI import and pasted tokens in `GitHubAuthenticator`, stored in our own
Keychain item under our own service name. Quota parsing in
`GitHubCopilotUsageClient`, mapping each snapshot to a `UsageLimit` and
preserving GitHub's own terminology in the display name. Treat `unlimited`,
absent quota, and permitted overage as first class states.

---

## Codex

Researched November 2026 against Codex CLI 0.167.2 on a ChatGPT Go account.

### Authentication mechanism

None on our side. Codex stores its ChatGPT sign-in in `~/.codex/auth.json` and
refreshes it itself. Reading that file and calling OpenAI's backend directly
(`chatgpt.com/backend-api/wham/usage`) was considered and rejected: it means
handling a secret, an undocumented endpoint, and a token that goes stale
whenever Codex has not run recently.

### Endpoint

`codex app-server` speaks JSON-RPC over stdio. It is the interface Codex
provides for editor integrations. The session is `initialize`, `initialized`,
`account/read` and `account/rateLimits/read`, written in one go. Two transport
details were found by testing:

- The server exits at end of input and drops replies it has not sent yet, so
  stdin has to stay open until both answers arrive. The process is stopped once
  they do.
- Replies can come back out of order, so they are matched by `id`.

A read takes about a second, mostly process start-up and one backend request.

### Is it official?

The protocol is published by Codex itself (`codex app-server generate-ts` and
`generate-json-schema` emit its types). It is marked experimental in
`codex app-server --help`. No OpenAI terms restrict a local client from
reading the user's own limits through it.

### Data available

- `rateLimits` and `rateLimitsByLimitId`: one bucket per metered limit (`codex`,
  plus model specific ones), each with a `primary` and `secondary` window of
  `usedPercent`, `windowDurationMins` and `resetsAt` (Unix seconds).
- `credits`: `hasCredits`, `unlimited` and a decimal-string `balance`.
- `rateLimitResetCredits`: free full resets granted by OpenAI, with an
  available count and per-credit expiry.
- `planType`, on both the snapshot and `account/read`.

Window lengths are stated, so cadence is read rather than guessed: Go reported a
single 43,200 minute (30-day) window. Plus and Pro are expected to report a
300 minute session and a 10,080 minute weekly window; that shape is inferred
from the protocol, not observed.

### Account states

- Signed out: `account/read` returns `account: null`, and the rate limit read
  fails with `-32600 "codex account authentication required to read rate
  limits"`. Captured with an empty `CODEX_HOME`.
- Signed in with an API key or a cloud provider: no ChatGPT limits exist.
- Unsupported Codex version: a `-32601` (method not found) or `-32602`
  (invalid params) error on `account/read` or `account/rateLimits/read` means
  the installed CLI speaks a different protocol version. Reported as such,
  without backing off, rather than as Codex being unreachable.
- Codex not installed: looked for at `/opt/homebrew/bin`, `/usr/local/bin`, and the copy bundled in the ChatGPT desktop app.

### Recommended implementation

`CodexAppServerClient` owns the process and the protocol; `CodexUsageMapper`
owns the wire format. Credits and reset credits are account details rather than
quotas, so they never reach the menu bar or notifications.

---

## Decisions that follow from this research

1. **No token counts are displayed for either provider.** Neither exposes them
   in the data actually used. The normalized model records what unit a figure is
   in, and the UI states what the provider exposes rather than converting it
   into something more impressive sounding.
2. **Claude is read from Claude Code's documented status line, never from its
   OAuth token.** Anthropic's terms say developers "may not collect, store, or
   intermediate Claude.ai credentials or session tokens". So Fumes holds no
   Claude credential and sends no request to Anthropic. Connecting is an explicit
   action that shows the exact change to `~/.claude/settings.json`. A copy of the
   token that early versions kept is removed (silently at launch, or by a button
   when macOS would prompt).
3. **Providers fail independently.** One provider erroring never blanks the
   other, in the menu bar or the popover.
4. **All undocumented dependencies live in exactly one type per provider**, so
   that an API change has a single place to be fixed.
5. **Credentials are read from and written to the Keychain only** (GitHub's; Fumes
   holds no Claude credential), never UserDefaults, never files, never logs. A redaction helper guards the logging
   path.

## Open questions

- Does Claude Code's status line ever carry per-model windows? Today it offers
  `five_hour` and `seven_day` only, so Fumes shows those two.
- How soon after a window resets does Claude Code send the new reading? Until it
  does, Fumes shows the session as 0% and says no newer figures have arrived.
- Codex on Plus and Pro: the five hour and weekly window shape is taken from
  the protocol, not a captured payload.

## Publishing

Fumes is a personal project. Its author owns the code and
publishes it under MIT, as source only (decided December 2026):

- Each user builds it for their own account and connects each provider
  themselves.
- Providers are named only to say whose usage is shown. No logos are included,
  and the README states that Fumes is not affiliated with any of them.
- GitHub's quota endpoint is undocumented and Codex's protocol is experimental.
  Both are disclosed, and either may change or be closed.
- This is the author's reading of the providers' terms, not legal advice. No
  legal opinion was obtained and no provider was asked. Users remain responsible
  for following their providers' terms.

Signed binaries, or a listing in a store or in Homebrew, would be a separate
decision.

## Sources

- [Claude Code legal and compliance](https://code.claude.com/docs/en/legal-and-compliance)
- [Claude Code status line](https://code.claude.com/docs/en/statusline)
- [GitHub billing usage REST API](https://docs.github.com/en/rest/billing/usage)
- [Fine grained PAT permissions](https://docs.github.com/en/rest/authentication/permissions-required-for-fine-grained-personal-access-tokens)
- [Copilot SDK usage and billing](https://docs.github.com/en/copilot/how-tos/copilot-sdk/features/usage-and-billing)
- [Monitoring Copilot usage and entitlements](https://docs.github.com/copilot/how-tos/monitoring-your-copilot-usage-and-entitlements)
- [Copilot moving to usage based billing](https://github.blog/news-insights/company-news/github-copilot-is-moving-to-usage-based-billing/)
