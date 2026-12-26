# Contributing to TouchMac

Thank you for your interest in contributing to TouchMac!

## Repository Layout

- `mac/` — Swift Package containing `TouchMacCore` (capture, video encoding, audio, input injection, HTTP/WebSocket server) and `TouchMacApp` (SwiftUI menu bar app).
- `pwa/` — Zero-build iPad Safari PWA client (`index.html`, `styles.css`, `app.js`, `manifest.json`).
- `ios/` — Reserved for the future native iPadOS SwiftUI client.
- `docs/` — Wire protocol specification (`docs/protocol.md`).

## Development Workflow

1. Build and test the macOS package:
   ```bash
   cd mac
   swift test
   swift build
   ```
2. Validate PWA JavaScript syntax:
   ```bash
   node --check pwa/app.js
   ```
3. Run the server locally:
   ```bash
   cd mac
   swift run TouchMacApp
   ```
   Edits to `pwa/` take effect immediately on reload in iPad Safari—no rebuild required.

## Commit & PR Guidelines

- Use [Conventional Commits](https://www.conventionalcommits.org/) (`feat:`, `fix:`, `docs:`, `refactor:`, `test:`, `chore:`).
- Keep changes focused and update `docs/protocol.md` whenever the WebSocket protocol changes.
- Ensure `swift test` passes with zero new compiler warnings.
