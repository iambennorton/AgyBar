# AgyBar Agent Guide

Locked-in V1 rules and architectural guardrails for agents working in this repository.

## Core Constraints
- **Language & deps:** Pure Swift (Swift 5.10+, zero third-party dependencies).
- **Target:** macOS 14+, Apple Silicon (`arm64`) only.
- **App identity:** Name `AgyBar`, bundle identifier `com.agybar.app`.
- **UI architecture:** Thin AppKit shell (`NSStatusItem` + `NSPopover`) hosting SwiftUI `PopoverView`. Do **not** use SwiftUI `MenuBarExtra`.
- **SwiftPM layout:** Two-target layout: `AgyBarCore` (library) + `AgyBar` (executable) + `AgyBarTests` (unit tests against `AgyBarCore`).
- **Unsandboxed menu bar app:** App Sandbox disabled; set `LSUIElement = true` in `Info.plist` and call `NSApp.setActivationPolicy(.accessory)` in `AppDelegate`.

## Data Source Guardrails
- Query quotas **exclusively** via `agy usage --json`.
- Always pass `AGY_CLI_DISABLE_AUTO_UPDATE=true` in the subprocess environment.
- **Never** scrape `daily-cloudcode-pa.googleapis.com`, SQLite `state.vscdb`, or macOS Keychain tokens.
- **Never** spawn a persistent `agy acp` daemon.
- Use tolerant dynamic decoding (`snake_case` / `camelCase`, optional `reset_time`, ISO-8601 with/without fractional seconds, unknown/disabled buckets) and preserve raw CLI stdout/stderr for the **Copy Raw JSON** diagnostics action.

## Refresh Strategy (Option 1 Locked)
- Self-contained event-driven Swift actor (`AgyClient`) with 20s timeout, coalesced `isRefreshing` guard, disk cache at `~/Library/Application Support/AgyBar/cache.json`, and 60s local countdown tick.
- Triggers:
  1. Recursive CoreServices `FSEvents` watcher on `~/.gemini/` with **60s** trailing debounce.
  2. One-shot timer at soonest `reset_time + 5s`.
  3. Deterministic popover-open staleness check (**3 minutes**).
  4. `NSWorkspace.didWakeNotification` + **60-minute** lazy fallback timer.
- Do **not** use `launchd` LaunchAgents or `DispatchSource` for `~/.gemini/` watching.

## Packaging & Distribution
- `scripts/bundle.sh` builds `swift build -c release --arch arm64`, assembles `AgyBar.app` (`com.agybar.app`, `LSUIElement = true`), ad-hoc signs with `codesign --force --deep --sign - AgyBar.app`, stages `AgyBar.app` + `/Applications` symlink, and outputs `AgyBar-macOS.dmg` via `hdiutil`.

## Deferred to V2
- Quota threshold notifications (`UserNotifications`).
- Google AI Credits tracking (`agy -p "/credits" --output-format json`).
