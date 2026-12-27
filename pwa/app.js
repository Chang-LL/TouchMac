(() => {
  'use strict';

  // --- DOM Elements ---
  const appEl = document.getElementById('app');
  const stageArea = document.getElementById('stageArea');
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
  const muteMacToggle = document.getElementById('muteMacToggle');
  const clamshellToggle = document.getElementById('clamshellToggle');
  const dimMacScreenToggle = document.getElementById('dimMacScreenToggle');
  const autoRedimRow = document.getElementById('autoRedimRow');
  const autoRedimSelect = document.getElementById('autoRedimSelect');
  const lockMacToggle = document.getElementById('lockMacToggle');
  const avoidStatusBarToggle = document.getElementById('avoidStatusBarToggle');
  const quickPillToggle = document.getElementById('quickPillToggle');
  const physicalKbToggle = document.getElementById('physicalKbToggle');
  const gameMacroToggle = document.getElementById('gameMacroToggle');
  const gameMacrosInput = document.getElementById('gameMacrosInput');
  const resetMacrosBtn = document.getElementById('resetMacrosBtn');
  const touchDirectBtn = document.getElementById('touchDirectBtn');
  const touchHoverBtn = document.getElementById('touchHoverBtn');
  const sidebarKeyboardBtn = document.getElementById('sidebarKeyboardBtn');
  const sidebarRightClickBtn = document.getElementById('sidebarRightClickBtn');
  const sidebarEscBtn = document.getElementById('sidebarEscBtn');
  const reconnectBtn = document.getElementById('reconnectBtn');
  const disconnectBtn = document.getElementById('disconnectBtn');

  const viewport = document.getElementById('viewport');
  const jpegCanvas = document.getElementById('jpegCanvas');
  const jpegCtx = jpegCanvas.getContext('2d', { alpha: false });
  const h264Video = document.getElementById('h264Video');
  const touchLayer = document.getElementById('touchLayer');
  const rippleLayer = document.getElementById('rippleLayer');

  const gameMacroBar = document.getElementById('gameMacroBar');
  const quickPill = document.getElementById('quickPill');
  const pillKeyboardBtn = document.getElementById('pillKeyboardBtn');
  const pillHoverBtn = document.getElementById('pillHoverBtn');
  const pillRightClickBtn = document.getElementById('pillRightClickBtn');
  const pillEscBtn = document.getElementById('pillEscBtn');

  const imeInput = document.getElementById('imeInput');
  const kbAccessoryBar = document.getElementById('kbAccessoryBar');
  const kbShiftModeBtn = document.getElementById('kbShiftModeBtn');
  const closeKeyboardBtn = document.getElementById('closeKeyboardBtn');

  const connectOverlay = document.getElementById('connectOverlay');
  const startConnectBtn = document.getElementById('startConnectBtn');
  const overlayDesc = document.getElementById('overlayDesc');
  const verifyCodeBox = document.getElementById('verifyCodeBox');
  const verifyCodeValue = document.getElementById('verifyCodeValue');

  // --- App State ---
  const SIDEBAR_STORAGE_KEY = 'touchmac_sidebar_collapsed';
  const DEVICE_ID_STORAGE_KEY = 'touchmac_device_id';
  const state = {
    ws: null,
    connected: false,
    authorized: false,
    deniedByHost: false,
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

  // --- Standalone iPad Top Status-Bar Safe Offset ---
  const AVOID_STATUS_BAR_KEY = 'touchmac_avoid_status_bar';
  const isStandalonePWA =
    window.navigator.standalone === true ||
    (window.matchMedia && window.matchMedia('(display-mode: standalone)').matches);

  function setAvoidStatusBar(enabled) {
    appEl.classList.toggle('avoid-status-bar', enabled);
    if (avoidStatusBarToggle) avoidStatusBarToggle.checked = enabled;
    try { localStorage.setItem(AVOID_STATUS_BAR_KEY, enabled ? '1' : '0'); } catch (_) {}
  }

  (() => {
    let saved = null;
    try { saved = localStorage.getItem(AVOID_STATUS_BAR_KEY); } catch (_) {}
    // Default ON when launched as fullscreen Home Screen PWA so top-right corner is never blocked by iPadOS status bar
    const initial = saved !== null ? saved === '1' : isStandalonePWA;
    setAvoidStatusBar(initial);
  })();

  if (avoidStatusBarToggle) {
    avoidStatusBarToggle.addEventListener('change', () => {
      setAvoidStatusBar(avoidStatusBarToggle.checked);
      showToast(avoidStatusBarToggle.checked ? '已开启顶部状态栏避让' : '已恢复贴顶全屏', 1400);
    });
  }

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

  // --- Persistent Client Device Identity ---
  function getOrCreateDeviceId() {
    try {
      let id = localStorage.getItem(DEVICE_ID_STORAGE_KEY);
      if (id) return id;
      if (window.crypto && typeof window.crypto.randomUUID === 'function') {
        id = window.crypto.randomUUID();
      } else {
        id = 'dev-' + Math.random().toString(36).slice(2) + '-' + Date.now().toString(36);
      }
      localStorage.setItem(DEVICE_ID_STORAGE_KEY, id);
      return id;
    } catch (_) {
      return 'dev-' + Date.now().toString(36);
    }
  }

  function detectDeviceName() {
    const ua = navigator.userAgent || '';
    const isTouchMac = navigator.platform === 'MacIntel' && navigator.maxTouchPoints > 1;
    if (/iPad/i.test(ua) || isTouchMac) return 'iPad (Safari)';
    if (/iPhone/i.test(ua)) return 'iPhone (Safari)';
    if (/Macintosh/i.test(ua)) return 'Mac 浏览器';
    if (/Android/i.test(ua)) return 'Android 设备';
    return '局域网浏览器';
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

    state.authorized = false;
    state.deniedByHost = false;
    verifyCodeBox.classList.add('hidden');
    startConnectBtn.disabled = true;
    startConnectBtn.textContent = '连接中...';
    setStatus('connecting', '正在连接...');

    const ws = new WebSocket(wsURL());
    ws.binaryType = 'arraybuffer';
    state.ws = ws;

    ws.onopen = () => {
      state.connected = true;
      setStatus('connecting', '正在验证设备...');
      sendJSON({
        type: 'auth',
        deviceId: getOrCreateDeviceId(),
        deviceName: detectDeviceName(),
      });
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
      state.authorized = false;
      setStatus('error', state.deniedByHost ? '已被 Mac 拒绝' : '连接已断开');
      fpsStat.textContent = '--';
      startConnectBtn.disabled = false;
      startConnectBtn.textContent = '重新连接';
      if (state.userInitiated && !state.deniedByHost) {
        state.reconnectTimer = setTimeout(connect, 1800);
      }
    };

    ws.onerror = () => {
      setStatus('error', '连接异常');
    };
  }

  function handleControlMessage(msg) {
    switch (msg.type) {
      case 'authPending':
        state.authorized = false;
        setStatus('connecting', '等待 Mac 确认...');
        connectOverlay.classList.remove('hidden');
        overlayDesc.textContent = `请在「${msg.hostName || 'Mac'}」弹窗上确认允许此设备连接`;
        verifyCodeValue.textContent = msg.verificationCode || '----';
        verifyCodeBox.classList.remove('hidden');
        startConnectBtn.disabled = true;
        startConnectBtn.textContent = '等待 Mac 确认...';
        break;

      case 'authDenied':
        state.authorized = false;
        state.deniedByHost = true;
        setStatus('error', 'Mac 已拒绝连接');
        connectOverlay.classList.remove('hidden');
        verifyCodeBox.classList.add('hidden');
        overlayDesc.textContent = msg.message || 'Mac 端已拒绝此次连接请求';
        startConnectBtn.disabled = false;
        startConnectBtn.textContent = '再次请求连接';
        showToast('Mac 端已拒绝连接', 3500);
        break;

      case 'hello':
        state.authorized = true;
        setStatus('connected', msg.hostName || '已连接 Mac');
        verifyCodeBox.classList.add('hidden');
        connectOverlay.classList.add('hidden');
        startConnectBtn.disabled = false;
        startConnectBtn.textContent = '开始连接';
        showToast('已连接到 Mac');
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
        if (muteMacToggle) {
          muteMacToggle.checked = msg.muteMacWhileConnected !== false;
        }
        if (clamshellToggle) {
          clamshellToggle.checked = msg.allowClamshellWhileConnected === true;
        }
        if (dimMacScreenToggle) {
          dimMacScreenToggle.checked = msg.dimMacScreenWhileConnected === true;
          if (autoRedimRow) autoRedimRow.classList.toggle('hidden', !dimMacScreenToggle.checked);
        }
        if (autoRedimSelect && typeof msg.autoRedimDelaySeconds === 'number') {
          autoRedimSelect.value = String(msg.autoRedimDelaySeconds);
        }
        if (lockMacToggle) {
          lockMacToggle.checked = msg.lockMacOnDisconnect === true;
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
    lastTouchEventTime: 0,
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
    gesture.lastTouchEventTime = performance.now();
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
        // Move cursor immediately for hover/highlight, but wait for either >12px swipe OR 180ms hold
        // before pressing leftDown so normal taps NEVER jitter into accidental drags or double-selects.
        gesture.mode = 'singlePending';
        sendMouse('move', pt.x, pt.y);
        cancelPendingLeftDown();
        gesture.pendingTimer = setTimeout(() => {
          if (gesture.mode === 'singlePending') {
            enterLeftDown(gesture.startX, gesture.startY);
          }
        }, 180);
      }
    } else if (touches.length === 2) {
      cancelPendingLeftDown();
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
    gesture.lastTouchEventTime = now;
    const touches = e.touches;

    if (touches.length === 1) {
      const t = touches[0];
      gesture.lastX = t.clientX;
      gesture.lastY = t.clientY;

      if (gesture.mode === 'singlePending') {
        const dist = Math.hypot(t.clientX - gesture.startX, t.clientY - gesture.startY);
        if (dist > 12) {
          // Intentional card/window drag: press down at exact start point then drag to current finger
          enterLeftDown(gesture.startX, gesture.startY);
          const curPt = clientToNormalized(t.clientX, t.clientY);
          sendMouse('drag', curPt.x, curPt.y);
        }
        return;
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
    gesture.lastTouchEventTime = performance.now();
    const remaining = e.touches.length;

    if (gesture.mode === 'singlePending' && remaining === 0) {
      // Crisp single tap at exact touch-down coordinate (no micro-drag, no double-trigger)
      cancelPendingLeftDown();
      const pt = clientToNormalized(gesture.startX, gesture.startY);
      sendMouse('click', pt.x, pt.y);
      spawnRipple(gesture.startX, gesture.startY, 'left');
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
    gesture.lastTouchEventTime = performance.now();
    if (gesture.mode === 'singleDragging') {
      sendMouse('up', state.lastNormX, state.lastNormY);
    }
    gesture.mode = 'idle';
  });

  // Support desktop/external mouse while strictly ignoring Safari's synthetic mouse events after touch
  let desktopMouseDown = false;
  function isGhostMouseAfterTouch() {
    return performance.now() - gesture.lastTouchEventTime < 800;
  }
  touchLayer.addEventListener('mousedown', (e) => {
    if (isGhostMouseAfterTouch()) return;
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
    if (isGhostMouseAfterTouch()) return;
    const pt = clientToNormalized(e.clientX, e.clientY);
    sendMouse(desktopMouseDown ? 'drag' : 'move', pt.x, pt.y);
  });
  window.addEventListener('mouseup', (e) => {
    if (!desktopMouseDown || isGhostMouseAfterTouch()) return;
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

  if (disconnectBtn) {
    disconnectBtn.addEventListener('click', () => {
      state.userInitiated = false;
      clearTimeout(state.reconnectTimer);
      sendJSON({ type: 'disconnect' });
      if (state.ws) {
        setTimeout(() => {
          try { state.ws && state.ws.close(); } catch (_) {}
        }, 80);
      }
      connectOverlay.classList.remove('hidden');
      verifyCodeBox.classList.add('hidden');
      overlayDesc.textContent = lockMacToggle && lockMacToggle.checked
        ? '已结束连接（Mac 已恢复亮度并自动锁屏）'
        : '已结束连接';
      startConnectBtn.disabled = false;
      startConnectBtn.textContent = '重新连接';
      setSidebarCollapsed(true);
    });
  }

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

  if (muteMacToggle) {
    muteMacToggle.addEventListener('change', () => {
      sendConfig({ muteMacWhileConnected: muteMacToggle.checked });
      showToast(muteMacToggle.checked ? '已开启：连接时自动静音 Mac' : '已关闭：Mac 与 iPad 同时播放', 1600);
    });
  }

  if (clamshellToggle) {
    clamshellToggle.addEventListener('change', () => {
      sendConfig({ allowClamshellWhileConnected: clamshellToggle.checked });
      showToast(clamshellToggle.checked ? '已开启：连接时允许合盖继续玩（需插电）' : '已关闭合盖防休眠', 1800);
    });
  }

  if (dimMacScreenToggle) {
    dimMacScreenToggle.addEventListener('change', () => {
      if (autoRedimRow) autoRedimRow.classList.toggle('hidden', !dimMacScreenToggle.checked);
      sendConfig({ dimMacScreenWhileConnected: dimMacScreenToggle.checked });
      showToast(dimMacScreenToggle.checked ? '已开启：连接时自动调黑 Mac 屏幕' : '已关闭并恢复 Mac 屏幕亮度', 1800);
    });
  }

  if (autoRedimSelect) {
    autoRedimSelect.addEventListener('change', () => {
      const sec = Number(autoRedimSelect.value);
      sendConfig({ autoRedimDelaySeconds: sec });
      showToast(sec > 0 ? `手动调亮后 ${sec} 秒自动再黑` : '已关闭自动再黑', 1600);
    });
  }

  if (lockMacToggle) {
    lockMacToggle.addEventListener('change', () => {
      sendConfig({ lockMacOnDisconnect: lockMacToggle.checked });
      showToast(lockMacToggle.checked ? '已开启：断开连接后自动锁屏 Mac' : '已关闭断开自动锁屏', 1800);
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

  function triggerQuickKey(keyCode, label, flags = []) {
    sendJSON({ type: 'key', action: 'tap', keyCode, flags });
    if (label) showToast(`已发送 ${label}`, 900);
  }

  pillRightClickBtn.addEventListener('click', triggerQuickRightClick);
  sidebarRightClickBtn.addEventListener('click', triggerQuickRightClick);
  pillEscBtn.addEventListener('click', () => triggerQuickKey(53, 'Esc'));
  sidebarEscBtn.addEventListener('click', () => triggerQuickKey(53, 'Esc'));

  // =========================================================================
  // 3-Layer Keyboard Engine (Virtual iPad Keyboard + Physical Passthrough + Game Macros)
  // =========================================================================

  // ANSI / macOS virtual CGKeyCode table
  const CODE_TO_MAC_KEYCODE = {
    KeyA: 0, KeyS: 1, KeyD: 2, KeyF: 3, KeyH: 4, KeyG: 5, KeyZ: 6, KeyX: 7,
    KeyC: 8, KeyV: 9, KeyB: 11, KeyQ: 12, KeyW: 13, KeyE: 14, KeyR: 15,
    KeyY: 16, KeyT: 17, Digit1: 18, Digit2: 19, Digit3: 20, Digit4: 21,
    Digit6: 22, Digit5: 23, Equal: 24, Digit9: 25, Digit7: 26, Minus: 27,
    Digit8: 28, Digit0: 29, BracketRight: 30, KeyO: 31, KeyU: 32,
    BracketLeft: 33, KeyI: 34, KeyP: 35, Enter: 36, KeyL: 37, KeyJ: 38,
    Quote: 39, KeyK: 40, Semicolon: 41, Backslash: 42, Comma: 43, Slash: 44,
    KeyN: 45, KeyM: 46, Period: 47, Tab: 48, Space: 49, Backquote: 50,
    Backspace: 51, Escape: 53,
    MetaRight: 54, MetaLeft: 55, ShiftLeft: 56, CapsLock: 57,
    AltLeft: 58, ControlLeft: 59, ShiftRight: 60, AltRight: 61, ControlRight: 62,
    F17: 64, F18: 79, F19: 80, F20: 90,
    F5: 96, F6: 97, F7: 98, F3: 99, F8: 100, F9: 101, F11: 103,
    F13: 105, F16: 106, F14: 107, F10: 109, F12: 111, F15: 113,
    Home: 115, PageUp: 116, Delete: 117, F4: 118, End: 119, F2: 120,
    PageDown: 121, F1: 122,
    ArrowLeft: 123, ArrowRight: 124, ArrowDown: 125, ArrowUp: 126,
  };

  function charToMacKeyCode(ch) {
    if (!ch || ch.length !== 1) return null;
    const upper = ch.toUpperCase();
    if (upper >= 'A' && upper <= 'Z') return CODE_TO_MAC_KEYCODE['Key' + upper];
    if (upper >= '0' && upper <= '9') return CODE_TO_MAC_KEYCODE['Digit' + upper];
    const map = {
      ' ': 49, '-': 27, '=': 24, '[': 33, ']': 30, '\\': 42,
      ';': 41, "'": 39, ',': 43, '.': 47, '/': 44, '`': 50,
    };
    return map[ch] ?? null;
  }

  function labelToMacKeyCode(token) {
    const t = token.trim();
    if (!t) return null;
    const lower = t.toLowerCase();
    const aliases = {
      esc: 53, escape: 53,
      space: 49, 空格: 49,
      enter: 36, return: 36, 回车: 36,
      tab: 48,
      backspace: 51, del: 117, delete: 117,
      left: 123, '←': 123,
      right: 124, '→': 124,
      down: 125, '↓': 125,
      up: 126, '↑': 126,
      f1: 122, f2: 120, f3: 99, f4: 118, f5: 96, f6: 97,
      f7: 98, f8: 100, f9: 101, f10: 109, f11: 103, f12: 111,
    };
    if (aliases[lower] !== undefined) return aliases[lower];
    if (t.length === 1) return charToMacKeyCode(t);
    return null;
  }

  // --- Layer 1: Native iPadOS Soft Keyboard + Floating Accessory Bar + Viewport Lift ---
  const KB_SHIFT_MODE_KEY = 'touchmac_kb_shift_mode';
  const modState = { cmd: 0, ctrl: 0, opt: 0, shift: 0 }; // 0=off, 1=armed(once), 2=locked
  let imeComposing = false;
  let kbShiftMode = 'shift'; // 'shift' (pan up at 1:1 clarity) | 'fit' (shrink full screen above keyboard)
  let lastAccTouchTime = 0;

  try {
    const savedMode = localStorage.getItem(KB_SHIFT_MODE_KEY);
    if (savedMode === 'shift' || savedMode === 'fit') kbShiftMode = savedMode;
  } catch (_) {}
  if (kbShiftModeBtn) {
    kbShiftModeBtn.textContent = kbShiftMode === 'shift' ? '上移' : '全览';
  }

  function activeModFlags() {
    return Object.entries(modState).filter(([, v]) => v > 0).map(([k]) => k);
  }

  function clearArmedMods() {
    let changed = false;
    for (const k of Object.keys(modState)) {
      if (modState[k] === 1) {
        modState[k] = 0;
        changed = true;
      }
    }
    if (changed) renderModButtons();
  }

  function renderModButtons() {
    kbAccessoryBar.querySelectorAll('.mod-key').forEach((btn) => {
      const mod = btn.dataset.mod;
      const v = modState[mod] || 0;
      btn.classList.toggle('armed', v === 1);
      btn.classList.toggle('locked', v === 2);
    });
  }

  function resetKeyboardViewportShift() {
    viewport.style.transform = '';
    viewport.style.bottom = '';
  }

  function applyKeyboardViewportShift(keyboardHeight) {
    if (kbAccessoryBar.classList.contains('hidden')) {
      resetKeyboardViewportShift();
      return;
    }

    const barHeight = kbAccessoryBar.offsetHeight || 48;
    const totalObstructed = keyboardHeight + barHeight;

    if (totalObstructed <= barHeight + 40) {
      // External keyboard or floating mini keyboard: only leave room for accessory bar
      viewport.style.transform = '';
      viewport.style.bottom = `${barHeight}px`;
      return;
    }

    if (kbShiftMode === 'fit') {
      // Fit entire Mac screen cleanly above the keyboard + accessory bar
      viewport.style.transform = '';
      viewport.style.bottom = `${totalObstructed}px`;
      return;
    }

    // 'shift' mode (default): keep full Retina size and pan upward so the clicked input box
    // sits comfortably above the keyboard without shrinking text!
    viewport.style.bottom = '0px';
    const stageRect = stageArea.getBoundingClientRect();
    const visibleBottom = stageRect.height - totalObstructed;
    const targetCursorY = state.lastNormY * stageRect.height;
    const marginAboveBar = 64;
    // If user clicked in the lower area (or default center), lift enough to uncover it clearly
    const desiredShift = Math.max(0, targetCursorY - (visibleBottom - marginAboveBar));
    const shiftY = Math.min(totalObstructed, Math.round(desiredShift));
    viewport.style.transform = shiftY > 0 ? `translateY(-${shiftY}px)` : '';
  }

  function updateAccessoryBarPosition() {
    if (kbAccessoryBar.classList.contains('hidden')) {
      resetKeyboardViewportShift();
      return;
    }
    const vv = window.visualViewport;
    let keyboardHeight = 0;
    if (vv) {
      keyboardHeight = Math.max(0, window.innerHeight - (vv.height + vv.offsetTop));
      kbAccessoryBar.style.bottom = `${keyboardHeight}px`;
    } else {
      kbAccessoryBar.style.bottom = '0px';
    }
    applyKeyboardViewportShift(keyboardHeight);
  }

  function openVirtualKeyboard() {
    if (!imeInput) return;
    imeInput.value = '';
    imeInput.focus({ preventScroll: true });
    kbAccessoryBar.classList.remove('hidden');
    pillKeyboardBtn.classList.add('active');
    updateAccessoryBarPosition();
    setTimeout(updateAccessoryBarPosition, 120);
    setTimeout(updateAccessoryBarPosition, 320);
    setTimeout(updateAccessoryBarPosition, 550);
  }

  function closeVirtualKeyboard() {
    if (imeInput) {
      imeInput.blur();
      imeInput.value = '';
    }
    kbAccessoryBar.classList.add('hidden');
    pillKeyboardBtn.classList.remove('active');
    resetKeyboardViewportShift();
    for (const k of Object.keys(modState)) modState[k] = 0;
    renderModButtons();
  }

  // Helper so iPadOS Safari buttons fire reliably on touch WITHOUT losing imeInput focus
  function bindAccessoryTap(btn, handler, keepFocus = true) {
    if (!btn) return;
    btn.addEventListener('mousedown', (e) => {
      if (keepFocus) e.preventDefault();
    });
    btn.addEventListener('touchstart', (e) => {
      if (keepFocus) e.preventDefault();
    }, { passive: false });
    btn.addEventListener('touchend', (e) => {
      e.preventDefault();
      lastAccTouchTime = performance.now();
      handler();
    }, { passive: false });
    btn.addEventListener('click', () => {
      if (performance.now() - lastAccTouchTime < 500) return;
      handler();
    });
  }

  pillKeyboardBtn.addEventListener('click', () => {
    if (document.activeElement === imeInput || !kbAccessoryBar.classList.contains('hidden')) {
      closeVirtualKeyboard();
    } else {
      openVirtualKeyboard();
    }
  });

  sidebarKeyboardBtn.addEventListener('click', () => {
    setSidebarCollapsed(true);
    openVirtualKeyboard();
  });

  bindAccessoryTap(closeKeyboardBtn, closeVirtualKeyboard, false);
  bindAccessoryTap(kbShiftModeBtn, () => {
    kbShiftMode = kbShiftMode === 'shift' ? 'fit' : 'shift';
    kbShiftModeBtn.textContent = kbShiftMode === 'shift' ? '上移' : '全览';
    try { localStorage.setItem(KB_SHIFT_MODE_KEY, kbShiftMode); } catch (_) {}
    updateAccessoryBarPosition();
    showToast(kbShiftMode === 'shift' ? '键盘画面：原大小上移（聚焦输入框）' : '键盘画面：整屏缩放在键盘上方', 1500);
  }, true);

  if (window.visualViewport) {
    window.visualViewport.addEventListener('resize', updateAccessoryBarPosition);
    window.visualViewport.addEventListener('scroll', updateAccessoryBarPosition);
  }

  imeInput.addEventListener('blur', () => {
    // Give accessory bar buttons a brief tick before hiding
    setTimeout(() => {
      if (document.activeElement !== imeInput) {
        kbAccessoryBar.classList.add('hidden');
        pillKeyboardBtn.classList.remove('active');
        resetKeyboardViewportShift();
      }
    }, 120);
  });

  // Accessory bar buttons (prevent focus loss so native iPad keyboard stays open, and trigger on touchend!)
  kbAccessoryBar.querySelectorAll('.kb-key:not(.kb-close):not(.kb-mode)').forEach((btn) => {
    bindAccessoryTap(btn, () => {
      if (btn.dataset.mod) {
        const m = btn.dataset.mod;
        modState[m] = (modState[m] + 1) % 3; // off -> armed(once) -> locked -> off
        renderModButtons();
      } else if (btn.dataset.keycode) {
        const keyCode = Number(btn.dataset.keycode);
        const flags = activeModFlags();
        sendJSON({ type: 'key', action: 'tap', keyCode, flags });
        clearArmedMods();
      }
    }, true);
  });

  // Handle Chinese/English IME composition & direct typing inside hidden imeInput
  imeInput.addEventListener('compositionstart', () => {
    imeComposing = true;
  });

  imeInput.addEventListener('compositionend', (e) => {
    imeComposing = false;
    const text = e.data || imeInput.value;
    imeInput.value = '';
    if (text) {
      sendJSON({ type: 'text', text });
    }
  });

  imeInput.addEventListener('beforeinput', (e) => {
    if (imeComposing) return;
    if (e.inputType === 'deleteContentBackward' && imeInput.value === '') {
      e.preventDefault();
      sendJSON({ type: 'key', action: 'tap', keyCode: 51, flags: activeModFlags() });
      clearArmedMods();
    } else if (e.inputType === 'insertLineBreak') {
      e.preventDefault();
      sendJSON({ type: 'key', action: 'tap', keyCode: 36, flags: activeModFlags() });
      clearArmedMods();
    }
  });

  imeInput.addEventListener('input', () => {
    if (imeComposing) return;
    const text = imeInput.value;
    imeInput.value = '';
    if (!text) return;

    const flags = activeModFlags();
    const hasShortcutMod = flags.some((f) => f === 'cmd' || f === 'ctrl' || f === 'opt');
    if (hasShortcutMod && text.length === 1) {
      const code = charToMacKeyCode(text);
      if (code !== null) {
        sendJSON({ type: 'key', action: 'tap', keyCode: code, flags });
        clearArmedMods();
        return;
      }
    }
    sendJSON({ type: 'text', text });
    clearArmedMods();
  });

  imeInput.addEventListener('keydown', (e) => {
    if (imeComposing || e.isComposing) return;
    const specialMap = {
      Backspace: 51,
      Enter: 36,
      Tab: 48,
      Escape: 53,
      ArrowLeft: 123,
      ArrowRight: 124,
      ArrowDown: 125,
      ArrowUp: 126,
    };
    if (specialMap[e.key] !== undefined) {
      e.preventDefault();
      const flags = new Set(activeModFlags());
      if (e.metaKey) flags.add('cmd');
      if (e.ctrlKey) flags.add('ctrl');
      if (e.altKey) flags.add('opt');
      if (e.shiftKey) flags.add('shift');
      sendJSON({ type: 'key', action: 'tap', keyCode: specialMap[e.key], flags: Array.from(flags) });
      clearArmedMods();
    }
  });

  // --- Layer 2: External Physical Keyboard Direct Passthrough ---
  const PHYSICAL_KB_KEY = 'touchmac_physical_kb';
  let physicalKbEnabled = true;
  try {
    const saved = localStorage.getItem(PHYSICAL_KB_KEY);
    if (saved !== null) physicalKbEnabled = saved === '1';
  } catch (_) {}
  if (physicalKbToggle) {
    physicalKbToggle.checked = physicalKbEnabled;
    physicalKbToggle.addEventListener('change', () => {
      physicalKbEnabled = physicalKbToggle.checked;
      try { localStorage.setItem(PHYSICAL_KB_KEY, physicalKbEnabled ? '1' : '0'); } catch (_) {}
      if (!physicalKbEnabled) sendJSON({ type: 'releaseAllKeys' });
    });
  }

  function eventModifiers(e) {
    const flags = [];
    if (e.metaKey) flags.push('cmd');
    if (e.ctrlKey) flags.push('ctrl');
    if (e.altKey) flags.push('opt');
    if (e.shiftKey) flags.push('shift');
    return flags;
  }

  function shouldPassPhysicalKey(e) {
    if (!physicalKbEnabled || !state.connected) return false;
    const active = document.activeElement;
    if (active && (active.tagName === 'INPUT' || active.tagName === 'TEXTAREA' || active.tagName === 'SELECT')) {
      return false;
    }
    // Keep plain '[' reserved for toggling the collapsible sidebar
    if (e.key === '[' && !e.metaKey && !e.ctrlKey && !e.altKey) return false;
    return true;
  }

  window.addEventListener('keydown', (e) => {
    if (!shouldPassPhysicalKey(e)) return;
    const macCode = CODE_TO_MAC_KEYCODE[e.code];
    if (macCode === undefined) return;
    e.preventDefault();
    sendJSON({ type: 'key', action: 'down', keyCode: macCode, flags: eventModifiers(e) });
  });

  window.addEventListener('keyup', (e) => {
    if (!shouldPassPhysicalKey(e)) return;
    const macCode = CODE_TO_MAC_KEYCODE[e.code];
    if (macCode === undefined) return;
    e.preventDefault();
    sendJSON({ type: 'key', action: 'up', keyCode: macCode, flags: eventModifiers(e) });
  });

  window.addEventListener('blur', () => {
    if (state.connected) sendJSON({ type: 'releaseAllKeys' });
  });
  document.addEventListener('visibilitychange', () => {
    if (document.hidden && state.connected) sendJSON({ type: 'releaseAllKeys' });
  });

  // --- Layer 3: Customizable Game Shortcut Bar ---
  const GAME_MACRO_VISIBLE_KEY = 'touchmac_game_macros_visible';
  const GAME_MACRO_LIST_KEY = 'touchmac_game_macros_list';
  const DEFAULT_MACROS = 'E, M, D, S, Space, 1, 2, 3, 4, 5';

  function renderGameMacroBar(rawSpec) {
    gameMacroBar.innerHTML = '';
    const tokens = rawSpec.split(/[,，]/).map((s) => s.trim()).filter(Boolean);
    for (const token of tokens) {
      const code = labelToMacKeyCode(token);
      if (code === null) continue;
      const btn = document.createElement('button');
      btn.type = 'button';
      btn.className = 'macro-key-btn';
      btn.textContent = token;
      btn.addEventListener('click', () => {
        triggerQuickKey(code, token);
      });
      gameMacroBar.appendChild(btn);
    }
  }

  (() => {
    let savedMacros = DEFAULT_MACROS;
    let savedVisible = false;
    try {
      const m = localStorage.getItem(GAME_MACRO_LIST_KEY);
      if (m) savedMacros = m;
      const v = localStorage.getItem(GAME_MACRO_VISIBLE_KEY);
      if (v !== null) savedVisible = v === '1';
    } catch (_) {}

    if (gameMacrosInput) gameMacrosInput.value = savedMacros;
    renderGameMacroBar(savedMacros);
    if (gameMacroToggle) gameMacroToggle.checked = savedVisible;
    gameMacroBar.classList.toggle('hidden', !savedVisible);
  })();

  if (gameMacroToggle) {
    gameMacroToggle.addEventListener('change', () => {
      const show = gameMacroToggle.checked;
      gameMacroBar.classList.toggle('hidden', !show);
      try { localStorage.setItem(GAME_MACRO_VISIBLE_KEY, show ? '1' : '0'); } catch (_) {}
    });
  }

  if (gameMacrosInput) {
    gameMacrosInput.addEventListener('change', () => {
      const val = gameMacrosInput.value.trim() || DEFAULT_MACROS;
      gameMacrosInput.value = val;
      renderGameMacroBar(val);
      try { localStorage.setItem(GAME_MACRO_LIST_KEY, val); } catch (_) {}
      showToast('已更新游戏快捷条', 1200);
    });
  }

  if (resetMacrosBtn) {
    resetMacrosBtn.addEventListener('click', () => {
      gameMacrosInput.value = DEFAULT_MACROS;
      renderGameMacroBar(DEFAULT_MACROS);
      try { localStorage.setItem(GAME_MACRO_LIST_KEY, DEFAULT_MACROS); } catch (_) {}
      showToast('已恢复默认游戏快捷条', 1200);
    });
  }
})();
