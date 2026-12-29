# Security policy

Fumes handles credentials: it stores a GitHub token in the Keychain, runs
command line tools, and, when you connect Claude, edits the `statusLine` setting
in Claude Code's `~/.claude/settings.json` and installs a small script that
saves your Claude limits. It does not read or store any Claude credential. Reports
about any of that are very welcome.

## Reporting a vulnerability

Please report privately, not in a public issue or pull request:

- Use GitHub's **Report a vulnerability** button on this repository's
  **Security** tab (private vulnerability reporting).

Include what you found, how to reproduce it, and the version or commit. You
should get an acknowledgement within a week. Please give a reasonable window to
fix the issue before disclosing it publicly.

## Scope

In scope: anything that could expose a credential (logs, crash output, process
arguments, files, network), let another process or file influence what Fumes
runs or sends, or make Fumes send a credential anywhere other than the
provider it belongs to.

Out of scope: the providers' own services and endpoints. Report those to
Anthropic, GitHub, or OpenAI directly.

## Supported versions

Only the latest release and the `main` branch receive fixes.
