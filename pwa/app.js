(() => {
  'use strict';

  // --- DOM Elements ---
  const appEl = document.getElementById('app');
  const toggleSidebarBtn = document.getElementById('toggleSidebarBtn');
  const collapseSidebarBtn = document.getElementById('collapseSidebarBtn');
  const statusDot = document.getElementById('statusDot');
  const hostLabel = document.getElementById('hostLabel');
  const fpsStat = document.getElementById('fpsStat');
  const resStat = document.getElementById('resStat');
  const modeStat = document.getElementById('modeStat');
  const topToast = document.getElementById('topToast');

  const sourceSelect = document.getElementById('sourceSelect');
  const refreshSourcesBtn = document.getElementById('refreshSourcesBtn');
  const modeJpegBtn = document.getElementById('modeJpegBtn');
  const modeH264Btn = document.getElementById('modeH264Btn');
  const qualityRange = document.getElementById('qualityRange');
  const qualityValue = document.getElementById('qualityValue');
  const maxWidthSelect = document.getElementById('maxWidthSelect');
  const fpsSelect = document.getElementById('fpsSelect');
  const losslessStillToggle = document.getElementById('losslessStillToggle');
  const audioToggle = document.getElementById('audioToggle');
  const quickPillToggle = document.getElementById('quickPillToggle');
  const touchDirectBtn = document.getElementById('touchDirectBtn');
  const touchHoverBtn = document.getElementById('touchHoverBtn');
  const sidebarRightClickBtn = document.getElementById('sidebarRightClickBtn');
  const sidebarEscBtn = document.getElementById('sidebarEscBtn');
  const sidebarSpaceBtn = document.getElementById('sidebarSpaceBtn');
  const reconnectBtn = document.getElementById('reconnectBtn');

  const viewport = document.getElementById('viewport');
  const jpegCanvas = document.getElementById('jpegCanvas');
  const jpegCtx = jpegCanvas.getContext('2d', { alpha: false });
  const h264Video = document.getElementById('h264Video');
  const touchLayer = document.getElementById('touchLayer');
  const rippleLayer = document.getElementById('rippleLayer');

  const quickPill = document.getElementById('quickPill');
  const pillHoverBtn = document.getElementById('pillHoverBtn');
  const pillRightClickBtn = document.getElementById('pillRightClickBtn');
  const pillEscBtn = document.getElementById('pillEscBtn');

  const connectOverlay = document.getElementById('connectOverlay');
  const startConnectBtn = document.getElementById('startConnectBtn');
  const overlayDesc = document.getElementById('overlayDesc');

  // --- App State ---
  const SIDEBAR_STORAGE_KEY = 'touchmac_sidebar_collapsed';
  const state = {
    ws: null,
    connected: false,
    mode: 'jpeg',
    codec: 'avc1.64002a',
    touchMode: 'direct', // 'direct' | 'hover'
    audioEnabled: true,
    frameWidth: 1920,
    frameHeight: 1080,
    lastNormX: 0.5,
    lastNormY: 0.5,
    framesInSecond: 0,
    lastFpsTick: performance.now(),
    reconnectTimer: null,
    toastTimer: null,
    userInitiated: false,
  };

  // --- Collapsible Sidebar (Desktop & Mobile + '[' shortcut + localStorage) ---
  function setSidebarCollapsed(collapsed) {
    appEl.classList.toggle('sidebar-collapsed', collapsed);
    try {
      localStorage.setItem(SIDEBAR_STORAGE_KEY, collapsed ? '1' : '0');
    } catch (_) {}
  }

  function toggleSidebar() {
    setSidebarCollapsed(!appEl.classList.contains('sidebar-collapsed'));
  }

  (() => {
    let saved = null;
    try { saved = localStorage.getItem(SIDEBAR_STORAGE_KEY); } catch (_) {}
    // Default collapsed on touch/smaller screens or if previously collapsed
    const initialCollapsed = saved !== null ? saved === '1' : true;
    setSidebarCollapsed(initialCollapsed);
  })();

  toggleSidebarBtn.addEventListener('click', toggleSidebar);
  collapseSidebarBtn.addEventListener('click', () => setSidebarCollapsed(true));
  window.addEventListener('keydown', (e) => {
    if (e.key === '[' && !e.metaKey && !e.ctrlKey && !e.altKey) {
      const tag = (e.target && e.target.tagName) || '';
      if (tag !== 'INPUT' && tag !== 'TEXTAREA' && tag !== 'SELECT') {
        e.preventDefault();
        toggleSidebar();
      }
    }
  });

  // --- Toast Helper ---
  function showToast(msg, duration = 2200) {
    topToast.textContent = msg;
    topToast.classList.remove('hidden');
    clearTimeout(state.toastTimer);
    state.toastTimer = setTimeout(() => {
      topToast.classList.add('hidden');
    }, duration);
  }

  function setStatus(status, label) {
    statusDot.className = 'status-dot ' + status;
    hostLabel.textContent = label;
  }

  // --- Audio Player (Low-Latency Web Audio Int16 PCM Ring Scheduler) ---
  const audioPlayer = {
    ctx: null,
    nextPlayTime: 0,
    unlock() {
      const AudioCtx = window.AudioContext || window.webkitAudioContext;
      if (!AudioCtx) return;
      if (!this.ctx) {
        this.ctx = new AudioCtx({ sampleRate: 48000 });
      }
      if (this.ctx.state === 'suspended') {
        this.ctx.resume().catch(() => {});
      }
      this.nextPlayTime = 0;
    },
    enqueuePCM(sampleRate, channels, bufferView) {
      if (!state.audioEnabled || !this.ctx || this.ctx.state !== 'running') return;
      const sampleCount = Math.floor(bufferView.byteLength / (2 * channels));
      if (sampleCount <= 0) return;

      const audioBuf = this.ctx.createBuffer(channels, sampleCount, sampleRate);
      const int16 = new Int16Array(bufferView.buffer, bufferView.byteOffset, sampleCount * channels);

      for (let ch = 0; ch < channels; ch++) {
        const channelData = audioBuf.getChannelData(ch);
        for (let i = 0; i < sampleCount; i++) {
          channelData[i] = int16[i * channels + ch] / 32768.0;
        }
      }

      const now = this.ctx.currentTime;
      // Keep jitter buffer tight (~55ms) and snap back if drift > 240ms
      if (this.nextPlayTime < now + 0.015 || this.nextPlayTime - now > 0.24) {
        this.nextPlayTime = now + 0.055;
      }

      const src = this.ctx.createBufferSource();
      src.buffer = audioBuf;
      src.connect(this.ctx.destination);
      src.start(this.nextPlayTime);
      this.nextPlayTime += audioBuf.duration;
    },
  };

  // --- Sharp JPEG / Lossless PNG Canvas Renderer ---
  let imageBusy = false;
  let pendingImageJob = null;
  let lastDrawnSeq = 0;

  function renderImageFrame(mimeType, width, height, seq, bytes, isLossless = false) {
    state.frameWidth = width;
    state.frameHeight = height;
    const job = { blob: new Blob([bytes], { type: mimeType }), seq, isLossless };
    if (imageBusy) {
      // Never overwrite a queued newer frame with an older one
      if (!pendingImageJob || seq >= pendingImageJob.seq) {
        pendingImageJob = job;
      }
      return;
    }
    decodeAndDrawImage(job);
  }

  function decodeAndDrawImage(job) {
    imageBusy = true;
    const finish = () => {
      imageBusy = false;
      if (pendingImageJob) {
        const next = pendingImageJob;
        pendingImageJob = null;
        decodeAndDrawImage(next);
      }
    };

    if (typeof createImageBitmap === 'function') {
      createImageBitmap(job.blob)
        .then((bitmap) => {
          if (job.seq >= lastDrawnSeq || lastDrawnSeq - job.seq > 1000) {
            lastDrawnSeq = job.seq;
            if (jpegCanvas.width !== bitmap.width || jpegCanvas.height !== bitmap.height) {
              jpegCanvas.width = bitmap.width;
              jpegCanvas.height = bitmap.height;
              resStat.textContent = `${bitmap.width}×${bitmap.height}`;
            }
            jpegCtx.drawImage(bitmap, 0, 0);
            if (job.isLossless) {
              modeStat.textContent = '无损';
            } else if (state.mode === 'jpeg') {
              modeStat.textContent = '锐利';
            }
            recordRenderedFrame();
          }
          bitmap.close();
        })
        .catch(() => {})
        .finally(finish);
    } else {
      const url = URL.createObjectURL(job.blob);
      const img = new Image();
      img.onload = () => {
        if (job.seq >= lastDrawnSeq || lastDrawnSeq - job.seq > 1000) {
          lastDrawnSeq = job.seq;
          if (jpegCanvas.width !== img.naturalWidth || jpegCanvas.height !== img.naturalHeight) {
            jpegCanvas.width = img.naturalWidth;
            jpegCanvas.height = img.naturalHeight;
            resStat.textContent = `${img.naturalWidth}×${img.naturalHeight}`;
          }
          jpegCtx.drawImage(img, 0, 0);
          recordRenderedFrame();
        }
        URL.revokeObjectURL(url);
        finish();
      };
      img.onerror = () => {
        URL.revokeObjectURL(url);
        finish();
      };
      img.src = url;
    }
  }

  // --- H.264 fMP4 ManagedMediaSource / MediaSource Renderer ---
  const h264Player = {
    mediaSource: null,
    sourceBuffer: null,
    objectURL: null,
    queue: [],
    initialized: false,
    reset() {
      this.queue = [];
      this.initialized = false;
      this.sourceBuffer = null;
      if (this.objectURL) {
        URL.revokeObjectURL(this.objectURL);
        this.objectURL = null;
      }
      this.mediaSource = null;
      h264Video.removeAttribute('src');
      h264Video.load();
    },
    init(initSegmentBytes, codec) {
      this.reset();
      const MSClass = window.ManagedMediaSource || window.MediaSource;
      if (!MSClass) {
        showToast('当前浏览器不支持 H.264 MSE，自动切回锐利直出');
        sendConfig({ mode: 'jpeg' });
        return;
      }

      // Mandatory on Safari for ManagedMediaSource to emit 'sourceopen'
      h264Video.disableRemotePlayback = true;
      h264Video.muted = true;
      h264Video.playsInline = true;

      const ms = new MSClass();
      this.mediaSource = ms;
      this.objectURL = URL.createObjectURL(ms);
      h264Video.src = this.objectURL;

      const mime = `video/mp4; codecs="${codec || 'avc1.64002a'}"`;
      ms.addEventListener('sourceopen', () => {
        if (this.mediaSource !== ms) return;
        try {
          if (!MSClass.isTypeSupported(mime)) {
            showToast('不支持该 H.264 编码配置，切回锐利直出');
            sendConfig({ mode: 'jpeg' });
            return;
          }
          const sb = ms.addSourceBuffer(mime);
          sb.mode = 'segments';
          this.sourceBuffer = sb;
          sb.addEventListener('updateend', () => this.flush());
          this.queue.push(initSegmentBytes);
          this.initialized = true;
          this.flush();
          h264Video.play().catch(() => {});
        } catch (err) {
          console.error('MSE init failed', err);
          showToast('H.264 初始化失败，切回锐利直出');
          sendConfig({ mode: 'jpeg' });
        }
      });
    },
    appendFragment(fragmentBytes, isKeyframe) {
      if (!this.initialized || !this.sourceBuffer) return;
      if (this.queue.length > 10) {
        // Trim backlog cleanly on next keyframe
        if (isKeyframe) {
          this.queue = [fragmentBytes];
        } else {
          return;
        }
      } else {
        this.queue.push(fragmentBytes);
      }
      this.flush();
      recordRenderedFrame();
    },
    flush() {
      const sb = this.sourceBuffer;
      if (!sb || sb.updating || this.queue.length === 0) return;
      if (this.mediaSource && this.mediaSource.readyState !== 'open') return;
      const chunk = this.queue.shift();
      try {
        sb.appendBuffer(chunk);
      } catch (err) {
        console.warn('appendBuffer error', err);
        this.queue = [];
        sendJSON({ type: 'requestKeyframe' });
      }
      this.keepLowLatency();
    },
    keepLowLatency() {
      try {
        if (h264Video.buffered.length > 0) {
          const end = h264Video.buffered.end(h264Video.buffered.length - 1);
          const lag = end - h264Video.currentTime;
          if (lag > 0.25) {
            h264Video.currentTime = Math.max(0, end - 0.04);
          }
          // Prune old buffer to avoid Safari memory pressure
          const start = h264Video.buffered.start(0);
          if (end - start > 8 && this.sourceBuffer && !this.sourceBuffer.updating) {
            this.sourceBuffer.remove(start, end - 2);
          }
        }
      } catch (_) {}
    },
  };

  function switchSurfaceForMode(mode) {
    state.mode = mode;
    modeJpegBtn.classList.toggle('active', mode === 'jpeg');
    modeH264Btn.classList.toggle('active', mode === 'h264');
    modeStat.textContent = mode === 'jpeg' ? '锐利' : 'H.264';

    if (mode === 'jpeg') {
      jpegCanvas.classList.remove('hidden');
      h264Video.classList.add('hidden');
      h264Player.reset();
    } else {
      jpegCanvas.classList.add('hidden');
      h264Video.classList.remove('hidden');
    }
  }

  function recordRenderedFrame() {
    state.framesInSecond += 1;
    const now = performance.now();
    if (now - state.lastFpsTick >= 1000) {
      const fps = Math.round((state.framesInSecond * 1000) / (now - state.lastFpsTick));
      fpsStat.textContent = `${fps}`;
      state.framesInSecond = 0;
      state.lastFpsTick = now;
    }
  }

  // --- WebSocket Connection ---
  function wsURL() {
    const proto = location.protocol === 'https:' ? 'wss:' : 'ws:';
    return `${proto}//${location.host}/ws`;
  }

  function sendJSON(obj) {
    if (state.ws && state.ws.readyState === WebSocket.OPEN) {
      state.ws.send(JSON.stringify(obj));
    }
  }

  function sendConfig(partial) {
    sendJSON({ type: 'config', ...partial });
  }

  function connect() {
    clearTimeout(state.reconnectTimer);
    if (state.ws) {
      try { state.ws.close(); } catch (_) {}
      state.ws = null;
    }

    setStatus('connecting', '正在连接...');
    const ws = new WebSocket(wsURL());
    ws.binaryType = 'arraybuffer';
    state.ws = ws;

    ws.onopen = () => {
      state.connected = true;
      setStatus('connected', '已连接 Mac');
      connectOverlay.classList.add('hidden');
      showToast('已连接到 Mac');
    };

    ws.onmessage = (event) => {
      if (typeof event.data === 'string') {
        handleControlMessage(JSON.parse(event.data));
      } else if (event.data instanceof ArrayBuffer) {
        handleBinaryPacket(event.data);
      }
    };

    ws.onclose = () => {
      state.connected = false;
      setStatus('error', '连接已断开');
      fpsStat.textContent = '--';
      if (state.userInitiated) {
        state.reconnectTimer = setTimeout(connect, 1800);
      }
    };

    ws.onerror = () => {
      setStatus('error', '连接异常');
    };
  }

  function handleControlMessage(msg) {
    switch (msg.type) {
      case 'hello':
        hostLabel.textContent = msg.hostName || 'Mac';
        populateSources(msg.sources || [], msg.activeSourceId);
        switchSurfaceForMode(msg.mode || 'jpeg');
        qualityRange.value = String(msg.quality || 92);
        qualityValue.textContent = `${qualityRange.value}%`;
        maxWidthSelect.value = String(msg.maxWidth || 2560);
        fpsSelect.value = String(msg.fps || 30);
        state.audioEnabled = msg.audioEnabled !== false;
        audioToggle.checked = state.audioEnabled;
        if (losslessStillToggle) {
          losslessStillToggle.checked = msg.losslessStill !== false;
        }
        if (msg.codec) state.codec = msg.codec;
        if (msg.sourceWidth && msg.sourceHeight) {
          state.frameWidth = msg.sourceWidth;
          state.frameHeight = msg.sourceHeight;
          resStat.textContent = `${msg.sourceWidth}×${msg.sourceHeight}`;
        }
        if (msg.permissions) {
          if (!msg.permissions.screenRecording) {
            showToast('请在 Mac 授予「屏幕录制」权限', 5000);
          } else if (!msg.permissions.accessibility) {
            showToast('请在 Mac 授予「辅助功能」权限以启用触控点击', 5000);
          }
        }
        break;

      case 'sources':
        populateSources(msg.sources || [], msg.activeSourceId);
        break;

      case 'streamInfo':
        if (msg.mode) switchSurfaceForMode(msg.mode);
        if (msg.codec) state.codec = msg.codec;
        if (msg.sourceWidth && msg.sourceHeight) {
          state.frameWidth = msg.sourceWidth;
          state.frameHeight = msg.sourceHeight;
          resStat.textContent = `${msg.sourceWidth}×${msg.sourceHeight}`;
        }
        if (msg.activeSourceId) {
          sourceSelect.value = msg.activeSourceId;
        }
        break;

      case 'error':
        showToast(msg.message || '服务端发生错误', 4500);
        break;
    }
  }

  function handleBinaryPacket(buffer) {
    if (buffer.byteLength < 5) return;
    const view = new DataView(buffer);
    const type = view.getUint8(0);

    switch (type) {
      case 0x01: { // Sharp JPEG frame
        if (buffer.byteLength <= 9) return;
        const w = view.getUint16(1, false);
        const h = view.getUint16(3, false);
        const seq = view.getUint32(5, false);
        const payload = new Uint8Array(buffer, 9);
        if (state.mode !== 'jpeg') switchSurfaceForMode('jpeg');
        renderImageFrame('image/jpeg', w, h, seq, payload, false);
        break;
      }

      case 0x05: { // Lossless PNG still refinement frame
        if (buffer.byteLength <= 9) return;
        const w = view.getUint16(1, false);
        const h = view.getUint16(3, false);
        const seq = view.getUint32(5, false);
        const payload = new Uint8Array(buffer, 9);
        if (state.mode !== 'jpeg') switchSurfaceForMode('jpeg');
        renderImageFrame('image/png', w, h, seq, payload, true);
        break;
      }

      case 0x02: { // H.264 fMP4 Init Segment
        if (buffer.byteLength <= 5) return;
        const w = view.getUint16(1, false);
        const h = view.getUint16(3, false);
        state.frameWidth = w;
        state.frameHeight = h;
        resStat.textContent = `${w}×${h}`;
        const initBytes = new Uint8Array(buffer, 5);
        if (state.mode !== 'h264') switchSurfaceForMode('h264');
        h264Player.init(initBytes, state.codec);
        break;
      }

      case 0x03: { // H.264 fMP4 Media Segment
        if (buffer.byteLength <= 6) return;
        const isKeyframe = (view.getUint8(1) & 0x01) !== 0;
        const fragBytes = new Uint8Array(buffer, 6);
        h264Player.appendFragment(fragBytes, isKeyframe);
        break;
      }

      case 0x04: { // Audio PCM Int16 interleaved
        if (buffer.byteLength <= 6) return;
        const sampleRate = view.getUint32(1, false);
        const channels = view.getUint8(5);
        const pcmBytes = new Uint8Array(buffer, 6);
        audioPlayer.enqueuePCM(sampleRate, channels, pcmBytes);
        break;
      }
    }
  }

  function populateSources(sources, activeId) {
    sourceSelect.innerHTML = '';
    for (const src of sources) {
      const opt = document.createElement('option');
      opt.value = src.id;
      const prefix = src.kind === 'display' ? '🖥️ ' : '🪟 ';
      opt.textContent = `${prefix}${src.title} (${src.width}×${src.height})`;
      if (src.id === activeId) opt.selected = true;
      sourceSelect.appendChild(opt);
    }
  }

  // --- Coordinate Mapping (Exact object-fit: contain math) ---
  function getContentRect() {
    const rect = viewport.getBoundingClientRect();
    let mediaW = state.frameWidth || 1920;
    let mediaH = state.frameHeight || 1080;
    if (state.mode === 'jpeg' && jpegCanvas.width > 0 && jpegCanvas.height > 0) {
      mediaW = jpegCanvas.width;
      mediaH = jpegCanvas.height;
    } else if (state.mode === 'h264' && h264Video.videoWidth > 0 && h264Video.videoHeight > 0) {
      mediaW = h264Video.videoWidth;
      mediaH = h264Video.videoHeight;
    }

    const containerRatio = rect.width / Math.max(1, rect.height);
    const mediaRatio = mediaW / Math.max(1, mediaH);

    let drawW, drawH, offsetX, offsetY;
    if (containerRatio > mediaRatio) {
      drawH = rect.height;
      drawW = drawH * mediaRatio;
      offsetX = (rect.width - drawW) / 2;
      offsetY = 0;
    } else {
      drawW = rect.width;
      drawH = drawW / mediaRatio;
      offsetX = 0;
      offsetY = (rect.height - drawH) / 2;
    }

    return {
      left: rect.left + offsetX,
      top: rect.top + offsetY,
      width: drawW,
      height: drawH,
    };
  }

  function clientToNormalized(clientX, clientY) {
    const box = getContentRect();
    const nx = Math.min(1, Math.max(0, (clientX - box.left) / Math.max(1, box.width)));
    const ny = Math.min(1, Math.max(0, (clientY - box.top) / Math.max(1, box.height)));
    state.lastNormX = nx;
    state.lastNormY = ny;
    return { x: nx, y: ny };
  }

  function spawnRipple(clientX, clientY, kind = 'left') {
    const rect = viewport.getBoundingClientRect();
    const el = document.createElement('div');
    el.className = 'touch-ripple' + (kind === 'right' ? ' right' : kind === 'hover' ? ' hover' : '');
    el.style.left = `${clientX - rect.left}px`;
    el.style.top = `${clientY - rect.top}px`;
    rippleLayer.appendChild(el);
    setTimeout(() => el.remove(), 320);
  }

  // --- Pure-Finger Direct Touch & Gesture Engine ---
  const gesture = {
    mode: 'idle', // 'idle' | 'singlePending' | 'singleDragging' | 'singleHover' | 'twoFinger'
    pendingTimer: null,
    startX: 0,
    startY: 0,
    lastX: 0,
    lastY: 0,
    twoStartTime: 0,
    twoStartMidX: 0,
    twoStartMidY: 0,
    twoLastMidX: 0,
    twoLastMidY: 0,
    twoMovedDist: 0,
    lastSendTime: 0,
  };

  function sendMouse(action, x, y) {
    sendJSON({ type: 'mouse', action, x, y });
  }

  function sendScroll(x, y, dx, dy) {
    sendJSON({ type: 'scroll', x, y, dx, dy });
  }

  function cancelPendingLeftDown() {
    if (gesture.pendingTimer) {
      clearTimeout(gesture.pendingTimer);
      gesture.pendingTimer = null;
    }
  }

  function enterLeftDown(clientX, clientY) {
    cancelPendingLeftDown();
    const pt = clientToNormalized(clientX, clientY);
    gesture.mode = 'singleDragging';
    sendMouse('down', pt.x, pt.y);
    spawnRipple(clientX, clientY, 'left');
  }

  touchLayer.addEventListener('touchstart', (e) => {
    e.preventDefault();
    audioPlayer.unlock();

    const touches = e.touches;
    if (touches.length === 1) {
      const t = touches[0];
      gesture.startX = t.clientX;
      gesture.startY = t.clientY;
      gesture.lastX = t.clientX;
      gesture.lastY = t.clientY;

      const pt = clientToNormalized(t.clientX, t.clientY);
      if (state.touchMode === 'hover') {
        gesture.mode = 'singleHover';
        sendMouse('move', pt.x, pt.y);
        spawnRipple(t.clientX, t.clientY, 'hover');
      } else {
        // Move cursor immediately; brief 35ms grace lets a 2nd finger land without causing a stray left-click
        gesture.mode = 'singlePending';
        sendMouse('move', pt.x, pt.y);
        cancelPendingLeftDown();
        gesture.pendingTimer = setTimeout(() => {
          if (gesture.mode === 'singlePending') {
            enterLeftDown(gesture.lastX, gesture.lastY);
          }
        }, 35);
      }
    } else if (touches.length === 2) {
      cancelPendingLeftDown();
      // If left button was already pressed briefly, release cleanly before entering two-finger gesture
      if (gesture.mode === 'singleDragging') {
        const pt = clientToNormalized(gesture.lastX, gesture.lastY);
        sendMouse('up', pt.x, pt.y);
      }

      const midX = (touches[0].clientX + touches[1].clientX) / 2;
      const midY = (touches[0].clientY + touches[1].clientY) / 2;
      gesture.mode = 'twoFinger';
      gesture.twoStartTime = performance.now();
      gesture.twoStartMidX = midX;
      gesture.twoStartMidY = midY;
      gesture.twoLastMidX = midX;
      gesture.twoLastMidY = midY;
      gesture.twoMovedDist = 0;
    }
  }, { passive: false });

  touchLayer.addEventListener('touchmove', (e) => {
    e.preventDefault();
    const now = performance.now();
    const touches = e.touches;

    if (touches.length === 1) {
      const t = touches[0];
      gesture.lastX = t.clientX;
      gesture.lastY = t.clientY;

      if (gesture.mode === 'singlePending') {
        const dist = Math.hypot(t.clientX - gesture.startX, t.clientY - gesture.startY);
        if (dist > 4) {
          enterLeftDown(gesture.startX, gesture.startY);
        } else {
          return;
        }
      }

      // Throttle pointer updates to ~60Hz for crisp, low-overhead tracking
      if (now - gesture.lastSendTime < 14) return;
      gesture.lastSendTime = now;

      const pt = clientToNormalized(t.clientX, t.clientY);
      if (gesture.mode === 'singleDragging') {
        sendMouse('drag', pt.x, pt.y);
      } else if (gesture.mode === 'singleHover') {
        sendMouse('move', pt.x, pt.y);
      }
    } else if (touches.length === 2 && gesture.mode === 'twoFinger') {
      const midX = (touches[0].clientX + touches[1].clientX) / 2;
      const midY = (touches[0].clientY + touches[1].clientY) / 2;
      const dx = midX - gesture.twoLastMidX;
      const dy = midY - gesture.twoLastMidY;
      gesture.twoMovedDist += Math.hypot(dx, dy);
      gesture.twoLastMidX = midX;
      gesture.twoLastMidY = midY;

      if (gesture.twoMovedDist > 14) {
        const pt = clientToNormalized(midX, midY);
        sendScroll(pt.x, pt.y, dx * 1.4, dy * 1.4);
      }
    }
  }, { passive: false });

  touchLayer.addEventListener('touchend', (e) => {
    e.preventDefault();
    const remaining = e.touches.length;

    if (gesture.mode === 'singlePending' && remaining === 0) {
      // Quick tap (<35ms): fire full left click (down + up)
      cancelPendingLeftDown();
      const pt = clientToNormalized(gesture.lastX, gesture.lastY);
      sendMouse('down', pt.x, pt.y);
      sendMouse('up', pt.x, pt.y);
      spawnRipple(gesture.lastX, gesture.lastY, 'left');
      gesture.mode = 'idle';
    } else if (gesture.mode === 'singleDragging' && remaining === 0) {
      const pt = clientToNormalized(gesture.lastX, gesture.lastY);
      sendMouse('up', pt.x, pt.y);
      gesture.mode = 'idle';
    } else if (gesture.mode === 'singleHover' && remaining === 0) {
      gesture.mode = 'idle';
    } else if (gesture.mode === 'twoFinger' && remaining === 0) {
      const elapsed = performance.now() - gesture.twoStartTime;
      if (elapsed < 300 && gesture.twoMovedDist < 16) {
        const pt = clientToNormalized(gesture.twoStartMidX, gesture.twoStartMidY);
        sendMouse('rightClick', pt.x, pt.y);
        spawnRipple(gesture.twoStartMidX, gesture.twoStartMidY, 'right');
      }
      gesture.mode = 'idle';
    }
  }, { passive: false });

  touchLayer.addEventListener('touchcancel', () => {
    cancelPendingLeftDown();
    if (gesture.mode === 'singleDragging') {
      sendMouse('up', state.lastNormX, state.lastNormY);
    }
    gesture.mode = 'idle';
  });

  // Also support desktop browser mouse testing seamlessly
  let desktopMouseDown = false;
  touchLayer.addEventListener('mousedown', (e) => {
    const pt = clientToNormalized(e.clientX, e.clientY);
    if (e.button === 2) {
      sendMouse('rightClick', pt.x, pt.y);
      spawnRipple(e.clientX, e.clientY, 'right');
      return;
    }
    desktopMouseDown = true;
    sendMouse('down', pt.x, pt.y);
    spawnRipple(e.clientX, e.clientY, 'left');
  });
  touchLayer.addEventListener('mousemove', (e) => {
    const pt = clientToNormalized(e.clientX, e.clientY);
    sendMouse(desktopMouseDown ? 'drag' : 'move', pt.x, pt.y);
  });
  window.addEventListener('mouseup', (e) => {
    if (!desktopMouseDown) return;
    desktopMouseDown = false;
    const pt = clientToNormalized(e.clientX, e.clientY);
    sendMouse('up', pt.x, pt.y);
  });
  touchLayer.addEventListener('contextmenu', (e) => e.preventDefault());
  touchLayer.addEventListener('wheel', (e) => {
    e.preventDefault();
    const pt = clientToNormalized(e.clientX, e.clientY);
    sendScroll(pt.x, pt.y, -e.deltaX, -e.deltaY);
  }, { passive: false });

  // --- Touch Mode UI Sync ---
  function setTouchMode(mode) {
    state.touchMode = mode;
    touchDirectBtn.classList.toggle('active', mode === 'direct');
    touchHoverBtn.classList.toggle('active', mode === 'hover');
    pillHoverBtn.textContent = mode === 'hover' ? '悬停中' : '直点';
    pillHoverBtn.classList.toggle('active', mode === 'hover');
    showToast(mode === 'hover' ? '悬停查看模式：滑动只移指针不点击' : '直点/拖拽模式', 1600);
  }

  // --- Controls Binding ---
  startConnectBtn.addEventListener('click', () => {
    state.userInitiated = true;
    audioPlayer.unlock();
    overlayDesc.textContent = '正在连接 Mac...';
    connect();
  });

  reconnectBtn.addEventListener('click', () => {
    state.userInitiated = true;
    audioPlayer.unlock();
    connect();
  });

  refreshSourcesBtn.addEventListener('click', () => {
    sendJSON({ type: 'refreshSources' });
    showToast('已刷新窗口列表', 1200);
  });

  sourceSelect.addEventListener('change', () => {
    if (sourceSelect.value) {
      sendConfig({ sourceId: sourceSelect.value });
      showToast('已切换捕获画面', 1400);
    }
  });

  modeJpegBtn.addEventListener('click', () => {
    switchSurfaceForMode('jpeg');
    sendConfig({ mode: 'jpeg' });
    showToast('已切换：锐利直出模式');
  });

  modeH264Btn.addEventListener('click', () => {
    switchSurfaceForMode('h264');
    sendConfig({ mode: 'h264' });
    showToast('已切换：H.264 硬件流模式');
  });

  qualityRange.addEventListener('input', () => {
    qualityValue.textContent = `${qualityRange.value}%`;
  });
  qualityRange.addEventListener('change', () => {
    sendConfig({ quality: Number(qualityRange.value) });
  });

  maxWidthSelect.addEventListener('change', () => {
    sendConfig({ maxWidth: Number(maxWidthSelect.value) });
  });

  fpsSelect.addEventListener('change', () => {
    sendConfig({ fps: Number(fpsSelect.value) });
  });

  audioToggle.addEventListener('change', () => {
    state.audioEnabled = audioToggle.checked;
    if (state.audioEnabled) audioPlayer.unlock();
    sendConfig({ audioEnabled: state.audioEnabled });
  });

  if (losslessStillToggle) {
    losslessStillToggle.addEventListener('change', () => {
      sendConfig({ losslessStill: losslessStillToggle.checked });
      showToast(losslessStillToggle.checked ? '已开启静止自动无损锐化' : '已关闭静止无损锐化', 1400);
    });
  }

  quickPillToggle.addEventListener('change', () => {
    quickPill.classList.toggle('hidden', !quickPillToggle.checked);
  });

  touchDirectBtn.addEventListener('click', () => setTouchMode('direct'));
  touchHoverBtn.addEventListener('click', () => setTouchMode('hover'));

  pillHoverBtn.addEventListener('click', () => {
    setTouchMode(state.touchMode === 'direct' ? 'hover' : 'direct');
  });

  function triggerQuickRightClick() {
    sendMouse('rightClick', state.lastNormX, state.lastNormY);
    showToast('已发送右键', 900);
  }

  function triggerQuickKey(keyCode, label) {
    sendJSON({ type: 'key', action: 'tap', keyCode });
    showToast(`已发送 ${label}`, 900);
  }

  pillRightClickBtn.addEventListener('click', triggerQuickRightClick);
  sidebarRightClickBtn.addEventListener('click', triggerQuickRightClick);
  pillEscBtn.addEventListener('click', () => triggerQuickKey(53, 'Esc'));
  sidebarEscBtn.addEventListener('click', () => triggerQuickKey(53, 'Esc'));
  sidebarSpaceBtn.addEventListener('click', () => triggerQuickKey(49, '空格'));
})();
