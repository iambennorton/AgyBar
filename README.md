# AgyBar

A lightweight native macOS menu bar tracker for Antigravity account quotas — works even when the Antigravity Desktop app, IDE, or CLI is completely closed.

## Features
- **Menu bar ring gauge:** Compact monochrome template `NSImage` (`18×18pt`) reflecting the tightest remaining quota percentage, with a native hover tooltip summary.
- **Dynamic quota buckets:** Iterates `agy usage --json` groups and buckets dynamically (Gemini 5-hour/Weekly, Third-Party 5-hour/Weekly, and any future pools).
- **Progress bars & pace markers:** Remaining percentage bars with a linear pace tick mark and subtle status label (`On pace`, `Ahead`, or `Behind`), plus local 60-second reset countdowns.
- **Event-driven efficiency:** No blind polling or persistent `agy` daemon:
  1. Recursive CoreServices `FSEvents` watcher on `~/.gemini/` with a 60-second trailing debounce.
  2. One-shot timer at the soonest `reset_time + 5s`.
  3. Deterministic popover-open staleness check (3 minutes).
  4. `NSWorkspace.didWakeNotification` plus a 60-minute lazy fallback timer.
- **Resilient errors & diagnostics:** Keeps showing cached quotas dimmed/stale with an inline error banner (**Retry**, **Copy Raw Output**, and **Binary Path** shortcut).
- **Inline Settings:** Launch at Login (`SMAppService.mainApp`), custom `agy` binary path override, and **Copy Raw JSON**.

## Requirements
- macOS 14+ (Sonoma or newer)
- Apple Silicon Mac (`arm64`)
- `agy` CLI installed and signed in to a Google AI account (v1.5.22+ supporting `agy usage --json`)

## Installation
1. Download **`AgyBar-macOS.dmg`** from the latest [GitHub Release](https://github.com/iambennorton/AgyBar/releases) (or GitHub Actions artifacts).
2. Open **`AgyBar-macOS.dmg`** and drag **`AgyBar.app`** into **`Applications`**.
3. Launch **`AgyBar`** from `/Applications`. Because the release binary is **ad-hoc signed** (not Apple-notarized), macOS Gatekeeper may block the first launch:
   - Open **System Settings → Privacy & Security**, scroll down, and click **Open Anyway** next to AgyBar.

## Troubleshooting
- **CLI not found:** macOS GUI apps do not inherit your shell `PATH`. AgyBar probes `~/.local/bin/agy`, `/opt/homebrew/bin/agy`, `/usr/local/bin/agy`, and falls back to `/bin/zsh -lc "which agy"`. If `agy` lives elsewhere, open the popover → gear icon → **Custom agy binary path**.
- **Schema mismatch / parse errors:** Click **Copy Raw Output** (or **Copy Raw JSON** in the footer/Settings) to inspect the exact CLI payload.

## Architecture
- **UI:** Thin AppKit shell (`NSStatusItem` + `NSPopover`) hosting SwiftUI `PopoverView` (zero third-party dependencies).
- **Targets (`Package.swift`):** `AgyBarCore` (tolerant models, parser, `AgyClient` actor) + `AgyBar` (AppKit/SwiftUI app) + `AgyBarTests`.
- **Guardrails:** Strictly invokes `agy usage --json` with `AGY_CLI_DISABLE_AUTO_UPDATE=true`. Never scrapes undocumented endpoints or Keychain tokens.
- **Packaging:** `scripts/bundle.sh` builds `--arch arm64`, ad-hoc signs `AgyBar.app`, and creates a drag-to-Applications `AgyBar-macOS.dmg` via `hdiutil`.
