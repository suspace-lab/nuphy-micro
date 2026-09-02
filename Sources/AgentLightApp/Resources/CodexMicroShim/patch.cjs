// Process-local node-hid shim. Adapted from maxxspotter/codex-micro-app,
// which in turn credits Marcel Pociot's codex-micro-stream-deck-emulator.
const fs = require("node:fs");
const net = require("node:net");
const os = require("node:os");
const path = require("node:path");
const { EventEmitter } = require("node:events");

const REPORT_SIZE = 64;
// This descriptor path is part of the private compatibility surface. The
// process/socket/log namespaces below are NuphyMicro-owned, but the path
// value remains unchanged to avoid changing ChatGPT's device matching.
const FAKE_PATH = "nuphybar-codex-micro-shim";
const FAKE_DESCRIPTOR = Object.freeze({
  vendorId: 0x303a,
  productId: 0x8360,
  path: FAKE_PATH,
  serialNumber: FAKE_PATH,
  manufacturer: "Work Louder",
  product: "Codex Micro",
  release: 0x0100,
  interface: 0,
  usagePage: 0xff00,
  usage: 0x01,
});

function defaultSocketPath() {
  return process.env.NUPHYMICRO_CODEX_MICRO_SOCKET ||
    path.join(os.tmpdir(), `nuphymicro-codex-micro-${process.getuid()}`, "device.sock");
}

function log(message) {
  const logPath = process.env.NUPHYMICRO_CODEX_MICRO_SHIM_LOG;
  if (!logPath) return;
  try { fs.appendFileSync(logPath, `[${new Date().toISOString()}] ${message}\n`); } catch {}
}

function toFrame(data) {
  const source = Buffer.isBuffer(data) ? data : Buffer.from(data);
  if (source.length === REPORT_SIZE) return source;
  const frame = Buffer.alloc(REPORT_SIZE);
  source.copy(frame, 0, 0, Math.min(source.length, REPORT_SIZE));
  return frame;
}

class FakeHIDAsync extends EventEmitter {
  constructor(socketPath) {
    super();
    this.socketPath = socketPath;
    this.socket = null;
    this.connected = false;
    this.receiveBuffer = Buffer.alloc(0);
    this.pendingFrames = [];
    this.connect();
  }

  connect() {
    const socket = net.createConnection(this.socketPath);
    this.socket = socket;
    socket.on("connect", () => {
      this.connected = true;
      log(`connected to Nuphy Micro at ${this.socketPath}`);
      for (const frame of this.pendingFrames) socket.write(frame);
      this.pendingFrames = [];
    });
    socket.on("data", (chunk) => {
      this.receiveBuffer = Buffer.concat([this.receiveBuffer, chunk]);
      while (this.receiveBuffer.length >= REPORT_SIZE) {
        const frame = Buffer.from(this.receiveBuffer.subarray(0, REPORT_SIZE));
        this.receiveBuffer = this.receiveBuffer.subarray(REPORT_SIZE);
        this.emit("data", frame);
      }
    });
    socket.on("error", (error) => {
      log(`socket error: ${error.message}`);
      if (this.listenerCount("error") > 0) this.emit("error", error);
    });
    socket.on("close", () => { this.connected = false; this.emit("close"); });
  }

  write(data) {
    const frame = toFrame(data);
    if (this.connected && this.socket) this.socket.write(frame);
    else this.pendingFrames.push(frame);
    return Promise.resolve(frame.length);
  }

  read(timeout) {
    return new Promise((resolve) => {
      const onData = (buffer) => { if (timer) clearTimeout(timer); resolve(buffer); };
      const timer = timeout ? setTimeout(() => {
        this.off("data", onData);
        resolve(Buffer.alloc(0));
      }, timeout) : null;
      this.once("data", onData);
    });
  }

  getDeviceInfo() { return { ...FAKE_DESCRIPTOR }; }
  sendFeatureReport() { return Promise.resolve(0); }
  getFeatureReport() { return Promise.resolve(Buffer.alloc(0)); }
  setNonBlocking() {}
  pause() {}
  resume() {}
  close() { try { this.socket?.end(); } catch {} return Promise.resolve(); }
}

function isFakeOpen(openPath, productID) {
  return openPath === FAKE_PATH ||
    (typeof openPath === "string" && openPath.includes(FAKE_PATH)) ||
    (openPath === FAKE_DESCRIPTOR.vendorId && productID === FAKE_DESCRIPTOR.productId);
}

function patchModule(real, options = {}) {
  const socketPath = options.socketPath || defaultSocketPath();
  const patched = Object.create(real);
  patched.devices = (...args) => {
    let devices = [];
    try { devices = real.devices(...args) || []; } catch {}
    return devices.concat([{ ...FAKE_DESCRIPTOR }]);
  };
  if (typeof real.devicesAsync === "function") {
    patched.devicesAsync = async (...args) => {
      let devices = [];
      try { devices = (await real.devicesAsync(...args)) || []; } catch {}
      return devices.concat([{ ...FAKE_DESCRIPTOR }]);
    };
  }
  if (real.HIDAsync) {
    patched.HIDAsync = new Proxy(real.HIDAsync, {
      get(target, property, receiver) {
        if (property === "open") {
          return (...args) => isFakeOpen(args[0], args[1])
            ? Promise.resolve(new FakeHIDAsync(socketPath))
            : Reflect.apply(real.HIDAsync.open, real.HIDAsync, args);
        }
        return Reflect.get(target, property, receiver);
      },
    });
  }
  log("node-hid patched; synthetic Codex Micro advertised");
  return patched;
}

function mergeSyntheticInterface(interfaces) {
  const values = Array.isArray(interfaces) ? interfaces : [];
  return values.some((entry) => entry?.path === FAKE_PATH)
    ? values : values.concat([{ ...FAKE_DESCRIPTOR }]);
}

function patchTopologyWatcher(real) {
  return new Proxy(real, {
    get(target, property) {
      if (property !== "findCodexMicroInterfaces") return Reflect.get(target, property, target);
      return (...args) => {
        let discovered = [];
        try { discovered = Reflect.apply(target.findCodexMicroInterfaces, target, args); } catch {}
        return discovered && typeof discovered.then === "function"
          ? discovered.then(mergeSyntheticInterface, () => mergeSyntheticInterface([]))
          : mergeSyntheticInterface(discovered);
      };
    },
  });
}

function looksLikeNodeHid(request, value) {
  return (typeof request === "string" && /(^|[\\/])node-hid($|[\\/.])/.test(request)) ||
    Boolean(value && typeof value.devices === "function" && value.HIDAsync);
}

function looksLikeTopologyWatcher(request, value) {
  return Boolean((typeof request === "string" &&
    /hid[-_]topology[-_]watcher(?:-addon)?(?:\.node)?$/i.test(request)) ||
    (value && typeof value.findCodexMicroInterfaces === "function" && typeof value.watch === "function"));
}

function installHook(options = {}) {
  const Module = require("node:module");
  const originalLoad = Module._load;
  const hidCache = new WeakMap();
  const topologyCache = new WeakMap();
  Module._load = function(request, parent, isMain) {
    const value = originalLoad.apply(this, arguments);
    if (looksLikeTopologyWatcher(request, value)) {
      if (!topologyCache.has(value)) topologyCache.set(value, patchTopologyWatcher(value));
      return topologyCache.get(value);
    }
    if (!looksLikeNodeHid(request, value)) return value;
    if (!hidCache.has(value)) hidCache.set(value, patchModule(value, options));
    return hidCache.get(value);
  };
  log(`hook installed; socket=${options.socketPath || defaultSocketPath()}`);
}

module.exports = { FAKE_DESCRIPTOR, FakeHIDAsync, patchModule, patchTopologyWatcher, installHook, defaultSocketPath };
