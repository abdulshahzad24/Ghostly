# Ghostly

A menu-bar design buddy for macOS 27: select & ask, moodboards, palette, ClipShelf (clipboard history) and DropHop (file shelf).

## Build

    ./build.sh            # build/Ghostly.app, ad-hoc signed, this Mac only
    ./build.sh dmg        # also build/Ghostly-<version>.dmg

## Release

Needs a paid Apple Developer account and a "Developer ID Application" certificate.

    xcrun notarytool store-credentials ghostly       # once
    SIGN_ID="Developer ID Application: NAME (TEAMID)" NOTARY_PROFILE=ghostly ./build.sh dmg

Distribution is direct download. The Mac App Store is not an option as built: the app is not sandboxed.

## Shortcuts (rebind in Ghostly → Shortcuts)

| Keys | Action |
|---|---|
| ⌃⌥G | Summon the bubble |
| ⌃⌥S | Select & ask |
| ⌃⌥H | Ghost on / off |
| ⌃⌥V | Clipboard to moodboard |
| ⌃⌥C | ClipShelf |
| ⌃⌥D | DropHop shelf |
| Shake the cursor | DropHop shelf (the ghost turns into it) |
| Hold ⌥⌘ | ClipShelf (the ghost turns into it; release to close) |

Moodboard: infinite canvas, scroll to pan, ⌘-scroll or pinch to zoom, Shift-drag box-selects, Shift-click toggles, ⌘A/C/X/V/D, ⌫ delete, V/H/N tools.

## Your own agent

Settings → Agent: Claude Code or Codex, using the CLI sign-in already on this Mac (no API keys). The agent runs
with no tools, MCP servers, hooks or plugins. The default is on-device.

## Custom CLI

Settings → Agent → Custom CLI: any command that prints its answer. The question goes to stdin, or replaces `{prompt}`;
`{image}` becomes the selection's PNG path. No shell is used. Ghostly cannot disable a custom command's tools.

## Email sign-in (optional)

Gates every agent (Claude Code, Codex, custom CLI) behind an emailed code. On-device answers need no account.

1. Create a Supabase project. Under Authentication → SMTP, add your Brevo SMTP host, login and SMTP key (these stay in Supabase, never in the app).
2. Under Authentication → Email templates, put `{{ .Token }}` in both the "Magic Link" and "Confirm signup" templates.
3. Create `supabase.config` next to `build.sh` with the project URL and the public (anon / publishable) key:

       SUPABASE_URL="https://YOURPROJECT.supabase.co"
       SUPABASE_ANON_KEY="..."

4. Run `./build.sh dmg`.
