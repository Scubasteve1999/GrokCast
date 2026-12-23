# CLAUDE.md — DayCast

Native SwiftUI iOS weather app (iOS 18+): Open-Meteo primary + NWS hybrid (US alerts/observations) + xAI Grok for AI weather features. App Store name is **DayCast**; codebase/Xcode scheme is **DayCast**.

Deeper background: `AGENTS.md` (full project rules — source of truth), `DesignSystem.md` (color/typography/spacing tokens — follow it for all UI work), `.grok/skills/daycast/SKILL.md` (detailed feature history), `docs/Agent-Handoff-Claude-Cursor.md` (Claude Code ↔ Cursor handoff).

**Always work from this repo's root**, wherever it is cloned (the folder may be named `DayCast` or `GrokCast`).
On the Mac, avoid `~/Documents/GrokCast`: it is an iCloud-synced mirror of the same repo, and git and
xcodebuild operations there can hang indefinitely.

`docs/*.html` is the marketing/support site: static HTML inside this repo, not a separate one.

## Commands

Run all commands from the app repo root above.

### Build

```bash
# Picks an iPhone 17 on the newest installed iOS. Use the ID; name lookups can fail with several runtimes.
SIM_ID=$(xcrun simctl list devices available | awk '/^--/{ios=/^-- iOS/} ios && /^ +iPhone 17 \(/' | tail -1 | grep -oE '[0-9A-F-]{36}')
xcodebuild -project DayCast.xcodeproj -scheme DayCast \
  -destination "id=$SIM_ID" build
```

### Test

Always run tests after non-trivial changes:

```bash
# Picks an iPhone 17 on the newest installed iOS. Use the ID; name lookups can fail with several runtimes.
SIM_ID=$(xcrun simctl list devices available | awk '/^--/{ios=/^-- iOS/} ios && /^ +iPhone 17 \(/' | tail -1 | grep -oE '[0-9A-F-]{36}')
xcodebuild -project DayCast.xcodeproj -scheme DayCast \
  -destination "id=$SIM_ID" test
```

Archive/TestFlight and project-regeneration commands: see `AGENTS.md`.

**Default simulator:** `iPhone 17` on the newest installed iOS. Never test on an older iOS when a newer one is installed.

## Hard rules

1. **Never commit secrets or API keys.** Keys live in the iOS Keychain (`KeychainService`) and gitignored `DayCast/Config/DeveloperAPIKey.swift` (TestFlight embed only). `GrokAPIConfiguration.swift` stays secrets-free. Stub templates live as `*.example` under `DayCast/Config/`.
2. **Never change entitlement / paywall / StoreKit Pro logic without explicit approval.**
3. Prefer **small, reviewable diffs**. Match existing code style exactly; clarity over cleverness.
4. **Do not introduce new dependencies** without asking.
5. **Always run tests** after non-trivial changes (see Test command).
6. **NWS is strictly additive.** Non-US locations or NWS failures must stay silent (no errors surfaced). Open-Meteo remains source of truth for primary forecast numbers.
7. Prefer plain `URLSession` + async/await; no new networking libraries.
8. `Identifiable` in Codable forecast models must use **stable Date-based IDs** (`var id: Date { time }`), never `UUID()`.
9. Widgets read App Group snapshots only — **never call weather/AI APIs from the widget extension**.

## Architecture

- Dark-first UI; reuse DesignTokens / TacticalCard / Haptic / ultraThinMaterial patterns — see `DesignSystem.md`.
- Lint with `swift-format` when touching formatting-sensitive files.
