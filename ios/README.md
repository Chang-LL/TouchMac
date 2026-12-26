# iOS / iPadOS 原生客户端（方案 B - 规划预留）

本目录预留给未来可能开发的原生 iPadOS SwiftUI 客户端。

- 将直接复用 `mac/` 中的 `TouchMacCore` 服务端与 `docs/protocol.md` 协议；
- 届时可通过原生 `Network.framework` + `AVSampleBufferDisplayLayer`（硬件解码 `0x05` 原始 H.264 帧）实现更低延迟、120Hz ProMotion 以及完整外接键鼠 / Apple Pencil 支持。
