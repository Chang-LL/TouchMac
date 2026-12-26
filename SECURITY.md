# Security Policy

## Scope & Threat Model

TouchMac is designed strictly for **trusted local area networks (LAN)** (for example, your home Wi-Fi between your Mac and iPad).

- **No cloud relay or telemetry**: Video, audio, and input events stay completely inside your local network.
- **Explicit Mac approval by default**: Every unrecognized device must be approved on the Mac (with a 4-digit verification code + client IP shown in a floating confirmation window) before any screen frames, audio, window lists, or input events are allowed. Users can choose **Always Allow** (stored locally in `UserDefaults`, revocable anytime), **Allow Once**, or **Deny**.
- **Do not expose port `8765` to the public Internet** (no port forwarding / public reverse proxy without adding TLS and strong authentication).

## macOS Permissions

TouchMac requests two standard macOS permissions, used strictly for local remote control:

1. **Screen Recording (`ScreenCaptureKit`)** — captures the selected display or application window and system audio. Capture automatically stops shortly after all clients disconnect.
2. **Accessibility (`CGEvent`)** — translates touch gestures received from your iPad into macOS mouse and keyboard events.

## Reporting a Vulnerability

If you discover a security issue, please open a private security advisory on GitHub or report it responsibly before public disclosure.
