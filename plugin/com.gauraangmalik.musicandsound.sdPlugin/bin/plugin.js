'use strict';
/**
 * Music and Sound: a Stream Deck plugin (SDK 2, the Node 20 that comes with Stream Deck, no dependencies).
 * Part of mac-music-and-sound (MIT license).
 *
 *   Playlist key   tap: next Apple Music playlist, hold: previous. Shows the playlist's cover.     (playlists.js)
 *   Music knob     turn: your music level, push: play / pause, tap the screen: move the music.    (musicdial.js)
 *   Sound knob     turn: the Mac's volume, push: mute, tap the screen: move the video or call.    (sounddial.js)
 *
 * The knobs work on their own; with the helpers installed (In Step, Desk Sound) they also show and move where sound plays.
 * Settings: ~/Library/Application Support/MusicAndSound/config.json. Log: ~/Library/Logs/MusicAndSound/plugin.log.
 * `node plugin.js --selftest` checks Music access and the playlist list without Stream Deck.
 */

const net = require('node:net');
const crypto = require('node:crypto');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { spawn } = require('node:child_process');

const PREFIX = 'com.gauraangmalik.musicandsound';
const ACTIONS = { [`${PREFIX}.playlist`]: 'playlist', [`${PREFIX}.music`]: 'music', [`${PREFIX}.sound`]: 'sound' };
const DIR = process.env.MUSICANDSOUND_DIR || path.join(os.homedir(), 'Library', 'Application Support', 'MusicAndSound');
const LOG = process.env.MUSICANDSOUND_LOG || path.join(os.homedir(), 'Library', 'Logs', 'MusicAndSound', 'plugin.log');
const POLL_MS = 30000; // the Music knob looks again this often while on screen (also after any change Desk Sound or In Step reports)

// ---------------------------------------------------------------- logging --

function log(...parts) {
  const line = `${new Date().toISOString()} ${parts.map((p) => (typeof p === 'string' ? p : JSON.stringify(p))).join(' ')}\n`;
  try {
    fs.mkdirSync(path.dirname(LOG), { recursive: true });
    try { if (fs.statSync(LOG).size > 512 * 1024) fs.truncateSync(LOG, 0); } catch { /* no log yet */ }
    fs.appendFileSync(LOG, line);
  } catch { /* logging must never break the plugin */ }
}

// --------------------------------------------------------------- settings --

let config = {}, configSeen = '';
/** config.json, read again whenever it changes. */
function settings() {
  try {
    const t = fs.readFileSync(path.join(DIR, 'config.json'), 'utf8');
    if (t !== configSeen) { config = JSON.parse(t) || {}; configSeen = t; }
  } catch (e) { if (e.code !== 'ENOENT' && configSeen !== 'bad') { log('config.json not read:', e.message); configSeen = 'bad'; } }
  return config;
}

// --------------------------------------------------------------- commands --

function run(cmd, args = [], { input = '', timeoutMs = 20000 } = {}) {
  return new Promise((resolve, reject) => {
    let child;
    try { child = spawn(cmd, args, { env: { ...process.env, PATH: `${process.env.PATH || ''}:/usr/bin:/bin:/usr/sbin:/sbin` } }); } catch (e) { reject(e); return; }
    let out = '', err = '';
    const timer = setTimeout(() => child.kill('SIGKILL'), timeoutMs);
    child.stdout.on('data', (d) => { out += d; });
    child.stderr.on('data', (d) => { err += d; });
    child.on('error', (e) => { clearTimeout(timer); reject(e); });
    child.on('close', (code, signal) => {
      clearTimeout(timer);
      if (code === 0) resolve(out.trim());
      else reject(new Error(`${path.basename(cmd)} failed (${signal || code}): ${(err || out).trim()}`));
    });
    child.stdin.on('error', () => { /* it may exit before reading */ });
    child.stdin.end(input);
  });
}
const imgUri = (name) => { try { return `data:image/png;base64,${fs.readFileSync(path.join(__dirname, '..', 'imgs', name)).toString('base64')}`; } catch { return null; } };

// ------------------------------------------------- minimal WebSocket client --
// Stream Deck talks to plugins over a local WebSocket. Node 20 has no built-in client, so this implements the small part
// of RFC 6455 needed here: handshake, masked client frames, text, fragments, ping/pong, close.

class WSClient {
  constructor(port, { onOpen, onMessage, onClose }) {
    Object.assign(this, { port, onOpen, onMessage, onClose, buf: Buffer.alloc(0), isOpen: false, fragments: null });
  }
  connect() {
    this.key = crypto.randomBytes(16).toString('base64');
    this.sock = net.connect({ host: '127.0.0.1', port: this.port });
    this.sock.setNoDelay(true);
    this.sock.on('connect', () => this.sock.write(['GET / HTTP/1.1', `Host: 127.0.0.1:${this.port}`, 'Upgrade: websocket', 'Connection: Upgrade',
      `Sec-WebSocket-Key: ${this.key}`, 'Sec-WebSocket-Version: 13', '', ''].join('\r\n')));
    this.sock.on('data', (chunk) => this._onData(chunk));
    this.sock.on('error', (e) => log('socket error:', e.message));
    this.sock.on('close', () => this.onClose());
  }
  sendJSON(obj) { if (this.isOpen) this._send(0x1, Buffer.from(JSON.stringify(obj), 'utf8')); }
  _onData(chunk) {
    this.buf = Buffer.concat([this.buf, chunk]);
    if (!this.isOpen) {
      const end = this.buf.indexOf('\r\n\r\n');
      if (end < 0) return;
      const head = this.buf.subarray(0, end).toString('latin1');
      const expected = crypto.createHash('sha1').update(`${this.key}258EAFA5-E914-47DA-95CA-C5AB0DC85B11`).digest('base64');
      if (!/^HTTP\/1\.1 101/.test(head) || (head.match(/^sec-websocket-accept:\s*(\S+)/im) || [])[1] !== expected) {
        log('handshake failed:', head.split('\r\n')[0]);
        this.sock.destroy();
        return;
      }
      this.buf = this.buf.subarray(end + 4);
      this.isOpen = true;
      this.onOpen();
    }
    for (;;) {
      if (this.buf.length < 2) return;
      const b0 = this.buf[0], b1 = this.buf[1];
      let len = b1 & 0x7f, off = 2;
      if (len === 126) { if (this.buf.length < 4) return; len = this.buf.readUInt16BE(2); off = 4; }
      else if (len === 127) { if (this.buf.length < 10) return; len = Number(this.buf.readBigUInt64BE(2)); off = 10; }
      const masked = (b1 & 0x80) !== 0, maskOff = off;
      if (masked) off += 4;
      if (this.buf.length < off + len) return;
      const payload = Buffer.from(this.buf.subarray(off, off + len));
      if (masked) for (let i = 0; i < len; i++) payload[i] ^= this.buf[maskOff + (i & 3)];
      this.buf = this.buf.subarray(off + len);
      this._onFrame((b0 & 0x80) !== 0, b0 & 0x0f, payload);
    }
  }
  _onFrame(fin, op, payload) {
    if (op === 0x8) { this._send(0x8, payload.subarray(0, 2)); this.sock.end(); return; }
    if (op === 0x9) { this._send(0xa, payload); return; }
    if (op === 0x1 || op === 0x2) { if (fin) this.onMessage(payload.toString('utf8')); else this.fragments = [payload]; return; }
    if (op === 0x0 && this.fragments) {
      this.fragments.push(payload);
      if (fin) { const whole = Buffer.concat(this.fragments); this.fragments = null; this.onMessage(whole.toString('utf8')); }
    }
  }
  _send(op, payload) {
    const len = payload.length;
    let header;
    if (len < 126) { header = Buffer.alloc(2); header[1] = 0x80 | len; }
    else if (len < 65536) { header = Buffer.alloc(4); header[1] = 0x80 | 126; header.writeUInt16BE(len, 2); }
    else { header = Buffer.alloc(10); header[1] = 0x80 | 127; header.writeBigUInt64BE(BigInt(len), 2); }
    header[0] = 0x80 | op;
    const mask = crypto.randomBytes(4), body = Buffer.alloc(len);
    for (let i = 0; i < len; i++) body[i] = payload[i] ^ mask[i & 3];
    this.sock.write(Buffer.concat([header, mask, body]));
  }
}

// ------------------------------------------------------------------ parts --

let sd = null;
const send = (msg) => sd && sd.sendJSON(msg);
const route = require('./route.js').attach({ dir: DIR, log, onChange: () => setImmediate(() => { music.paint(); music.read(); sound.paint(); }) });
const sound = require('./sounddial.js').attach({ send, log, route, icons: { on: imgUri('sound-on@2x.png'), off: imgUri('sound-off@2x.png') } });
const music = require('./musicdial.js').attach({ send, run, log, route, dir: DIR, settings, icons: { on: imgUri('sound-music@2x.png'), off: imgUri('sound-music-off@2x.png') } });
const playlists = require('./playlists.js').attach({ send, run, log, dir: DIR, settings });
const PARTS = { playlist: playlists, music, sound };

// ----------------------------------------------------------------- events --

const knobs = new Map(); // context -> { kind, down, turned }

function handle(msg) {
  const kind = ACTIONS[msg.action] || (knobs.get(msg.context) || {}).kind;
  const part = PARTS[kind];
  const p = msg.payload || {};
  switch (msg.event) {
    case 'willAppear':
      if (!part) return;
      knobs.set(msg.context, { kind, down: false, turned: false });
      return part.show(msg.context);
    case 'willDisappear':
      knobs.delete(msg.context);
      if (part) part.hide(msg.context);
      return;
    case 'keyDown': if (kind === 'playlist') playlists.keyDown(msg.context); return;
    case 'keyUp': if (kind === 'playlist') playlists.keyUp(msg.context); return;
    case 'dialRotate': {
      const k = knobs.get(msg.context);
      if (!k || kind === 'playlist') return;
      if (p.pressed) k.turned = true;
      return part.turn(msg.context, Number(p.ticks) || 0);
    }
    case 'dialDown': { const k = knobs.get(msg.context); if (k) { k.down = true; k.turned = false; } return; }
    case 'dialUp': {
      const k = knobs.get(msg.context);
      if (!k || !k.down) return;
      k.down = false;
      if (!k.turned && part && part.press) part.press(msg.context); // a turn while pushed is not a push
      return;
    }
    case 'touchTap': if (part && part.tap) part.tap(msg.context); return;
    case 'applicationDidLaunch':
    case 'applicationDidTerminate':
      if (p.application === 'com.apple.Music') setTimeout(() => { music.read(); playlists.refreshAll(); }, 3000).unref();
      return;
    case 'systemDidWakeUp': music.read(); playlists.refreshAll(); return;
    default:
  }
}

function main() {
  const args = {};
  const argv = process.argv.slice(2);
  for (let i = 0; i < argv.length - 1; i++) if (argv[i].startsWith('-')) args[argv[i].replace(/^-+/, '')] = argv[++i];
  const port = Number(args.port);
  if (!port || !args.pluginUUID || !args.registerEvent) { log('missing launch arguments: Stream Deck starts this'); process.exit(1); }
  process.on('uncaughtException', (e) => log('uncaught:', e.stack || e.message));
  process.on('unhandledRejection', (e) => log('unhandled:', (e && e.stack) || String(e)));
  log(`starting (node ${process.version})`);
  sd = new WSClient(port, {
    onOpen: () => { sd.sendJSON({ event: args.registerEvent, uuid: args.pluginUUID }); log('registered with Stream Deck'); },
    onMessage: (text) => {
      let msg;
      try { msg = JSON.parse(text); } catch { return; }
      Promise.resolve().then(() => handle(msg)).catch((e) => log('handler error:', e.stack || e.message));
    },
    onClose: () => { log('Stream Deck closed the connection'); process.exit(0); },
  });
  sd.connect();
  playlists.prepare();
  setInterval(() => music.read(), POLL_MS).unref();
}

async function selftest() {
  console.log('settings file :', path.join(DIR, 'config.json'), fs.existsSync(path.join(DIR, 'config.json')) ? '' : '(missing: the defaults are used)');
  console.log('speaker       :', settings().speaker || '(none set)');
  const list = await playlists.list();
  console.log(`playlists     : ${list.length}`);
  for (const p of list) console.log(`  ${p.name}${p.shuffle ? '  (shuffle)' : ''}`);
  for (const name of playlists.missing()) console.log(`  not found: ${name}`);
}

if (process.argv.includes('--selftest')) selftest().catch((e) => { console.error('selftest failed:', e.message); process.exit(1); });
else main();
