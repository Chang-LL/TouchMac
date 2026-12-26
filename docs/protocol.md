# TouchMac Wire Protocol (v1)

TouchMac serves both static PWA assets and the real-time WebSocket endpoint on a single TCP port (default `8765`).

- HTTP static files: `GET /`, `GET /app.js`, `GET /styles.css`, `GET /manifest.json`, `GET /icon.svg`
- WebSocket stream & control: `GET /ws` (RFC 6455 upgrade)

---

## 1. Binary Frames (Server -> Client)

Every binary WebSocket frame starts with a 1-byte packet type header:

### `0x01` — Sharp Frame (JPEG)
| Offset | Size | Type | Description |
| --- | --- | --- | --- |
| 0 | 1 | `UInt8` | `0x01` |
| 1 | 2 | `UInt16 BE` | Encoded frame width (px) |
| 3 | 2 | `UInt16 BE` | Encoded frame height (px) |
| 5 | 4 | `UInt32 BE` | Monotonic frame sequence number |
| 9 | N | `Bytes` | JPEG payload |

### `0x02` — H.264 fMP4 Init Segment (`ftyp` + `moov`)
| Offset | Size | Type | Description |
| --- | --- | --- | --- |
| 0 | 1 | `UInt8` | `0x02` |
| 1 | 2 | `UInt16 BE` | Video width (px) |
| 3 | 2 | `UInt16 BE` | Video height (px) |
| 5 | N | `Bytes` | ISO BMFF initialization segment (`ftyp` + `moov`) |

### `0x03` — H.264 fMP4 Media Segment (`moof` + `mdat`)
| Offset | Size | Type | Description |
| --- | --- | --- | --- |
| 0 | 1 | `UInt8` | `0x03` |
| 1 | 1 | `UInt8` | Flags (`bit 0 = 1` for IDR keyframe) |
| 2 | 4 | `UInt32 BE` | Fragment sequence number |
| 6 | N | `Bytes` | ISO BMFF media fragment (`moof` + `mdat`) |

### `0x04` — System Audio (PCM Int16 Interleaved)
| Offset | Size | Type | Description |
| --- | --- | --- | --- |
| 0 | 1 | `UInt8` | `0x04` |
| 1 | 4 | `UInt32 BE` | Sample rate (e.g. `48000`) |
| 5 | 1 | `UInt8` | Channel count (`2`) |
| 6 | N | `Int16 LE[]` | Interleaved 16-bit signed PCM samples |

### `0x05` — Lossless Still Refinement Frame (PNG)
| Offset | Size | Type | Description |
| --- | --- | --- | --- |
| 0 | 1 | `UInt8` | `0x05` |
| 1 | 2 | `UInt16 BE` | Encoded frame width (px) |
| 3 | 2 | `UInt16 BE` | Encoded frame height (px) |
| 5 | 4 | `UInt32 BE` | Monotonic frame sequence number |
| 9 | N | `Bytes` | Lossless PNG payload emitted after screen motion settles |

---

## 2. JSON Control Messages (Text WebSocket Frames)

### Server -> Client
- `authPending`: Sent to unapproved clients while waiting for Mac-side user confirmation (`hostName`, `verificationCode`). No video/audio/sources are transmitted until approved.
- `authDenied`: Sent when the Mac user rejects the connection request; the server immediately closes the socket.
- `hello`: Initial state sent after approval, with available sources, current config, permissions, and server info.
- `sources`: Updated list of captureable displays and windows.
- `streamInfo`: Emitted whenever video mode, codec string, or source dimensions change.
- `error`: Non-fatal status or permission warning message.

### Client -> Server
- `auth` (must be sent first on WebSocket open):
  ```json
  { "type": "auth", "deviceId": "uuid-persisted-on-client", "deviceName": "iPad (Safari)" }
  ```
- `mouse`:
  ```json
  { "type": "mouse", "action": "move|down|drag|up|rightClick|doubleClick", "x": 0.5, "y": 0.5 }
  ```
  `x` and `y` are normalized `[0.0, 1.0]` coordinates relative to the active capture source.
- `scroll`:
  ```json
  { "type": "scroll", "x": 0.5, "y": 0.5, "dx": 0, "dy": -3 }
  ```
- `key`:
  ```json
  { "type": "key", "action": "tap|down|up", "keyCode": 8, "flags": ["cmd"] }
  ```
- `text`:
  ```json
  { "type": "text", "text": "杀戮尖塔" }
  ```
  Injects arbitrary UTF-16 Unicode text directly via `CGEvent.keyboardSetUnicodeString` independent of macOS active IME.
- `releaseAllKeys`:
  ```json
  { "type": "releaseAllKeys" }
  ```
- `config`:
  ```json
  { "type": "config", "mode": "jpeg|h264", "quality": 92, "fps": 30, "maxWidth": 2560, "audioEnabled": true, "muteMacWhileConnected": true, "losslessStill": true, "sourceId": "display:1" }
  ```
- `refreshSources`: Requests an updated list of displays and windows.
- `requestKeyframe`: Requests an immediate IDR keyframe (for H.264 mode) or fresh JPEG frame.
