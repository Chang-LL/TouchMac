# Changelog

All notable changes to **TouchMac** will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

## [0.1.0] - 2026-12-27

### Added
- **macOS Native Server (`TouchMacCore` + `TouchMacApp`)**: Zero third-party dependencies using `ScreenCaptureKit`, `VideoToolbox`, `Network.framework`, `CoreAudio`, `IOKit`, and native `NSStatusItem + NSPopover` menu bar UI.
- **Dual Video Engines**:
  - *Sharp Mode* (Retina `captureResolution = .best`, 2560px default, 92% JPEG + 220ms progressive lossless PNG still refinement).
  - *H.264 fMP4 Mode* (`VideoToolbox` hardware H.264 + ISO BMFF fMP4 muxer for Safari `ManagedMediaSource` / `MediaSource`).
- **System Audio + Auto-Mute**: Real-time 48kHz PCM audio streaming with automatic Mac speaker mute while connected (restored on disconnect).
- **iPad Safari Fullscreen PWA (`pwa/`)**:
  - Direct-touch single-tap / drag / two-finger right-click / two-finger scroll + hover inspection mode.
  - 3-layer keyboard: native iPadOS soft keyboard (with Unicode Chinese/English injection, floating modifier/arrow accessory bar, and adaptive viewport lift above keyboard), external physical keyboard passthrough, and customizable game shortcut bar.
  - Collapsible control sidebar (`[` shortcut + `localStorage` persistence), standalone top status-bar safe offset, and explicit "结束连接" button.
- **LAN Security & Anti-Self-Control**:
  - Floating Mac approval panel with 4-digit verification code, IP display, Always Allow / Allow Once / Deny, and trusted device revocation.
  - 3-layer isolation ensuring remote iPad input cannot view or interact with TouchMac's own approval/control UI.
- **Power, Display & Packaging**:
  - Route 1 auto keep-awake (`IOPMAssertion`) + optional plugged-in Clamshell virtual display toggle (auto-tears down on disconnect).
  - Auto-dim Mac screen backlight to 0% while connected (via `DisplayServices`), configurable auto re-dim after manual F2 brighten (60s default), auto-restore brightness on disconnect/approval prompt, and optional auto-lock Mac on disconnect (`SACLockScreenImmediate`).
  - Native macOS `AppIcon.icns` + iPad Home Screen PNG icons, persistent local code-signing detection, and automated `.zip`/`.dmg` GitHub Release CD workflow.
