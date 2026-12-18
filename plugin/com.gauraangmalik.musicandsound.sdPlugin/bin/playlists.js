'use strict';
// Playlist key: tap for the next Apple Music playlist, hold for the previous one. The key shows the playlist's cover.
//
// Which playlists, in what order: "playlists" in config.json.
//   "order":   names, in order (case and outer spaces don't matter; "Songs" is your whole library). Empty: every playlist you
//              made yourself, plus Songs, in Music's sidebar order.
//   "shuffle": the names that play shuffled; the rest play in order.
//   "skip":    names to leave out of the automatic order.
// Playlists are followed by Music's own id once found, so renaming one doesn't lose your place.
//
// The cover: the playlist's own picture, as Music shows it (PlaylistArt.app reads it with Apple's MusicKit); if it has
// none, a 2 x 2 grid of its first four albums, like Music makes. Covers are kept in ~/Library/Caches. Music is never
// opened just to draw a key: only a press starts it.
const fs = require('node:fs');
const fsp = require('node:fs/promises');
const os = require('node:os');
const path = require('node:path');

const PID = /^[0-9A-F]{16}$/i; // Music's persistent ids
const HOLD_MS = 500, SETTLE_MS = 4000, BURST_MS = 600, QUIET_MS = 300, PX = 144;
const SEP = String.fromCharCode(31), REC = String.fromCharCode(30);

const LIST = `on run argv
	tell application "Music"
		set ids to persistent ID of every playlist
		set nms to name of every playlist
		set kinds to special kind of every playlist
		set classes to class of every playlist
	end tell
	set out to {}
	repeat with i from 1 to count of ids
		set end of out to (item i of ids) & (character id 31) & ((item i of kinds) as text) & (character id 31) & ((item i of classes) as text) & (character id 31) & (item i of nms)
	end repeat
	set AppleScript's text item delimiters to (character id 30)
	return out as text
end run`;
const COUNTS = `on run argv
	set out to {}
	tell application "Music"
		repeat with i in argv
			try
				set end of out to (count of tracks of (first playlist whose persistent ID is (i as text))) as text
			on error
				set end of out to "0"
			end try
		end repeat
	end tell
	set AppleScript's text item delimiters to ","
	return out as text
end run`;
const PLAY = `on run argv
	set want to (item 2 of argv) is "true"
	tell application "Music"
		set p to (first playlist whose persistent ID is (item 1 of argv))
		set shuffle enabled to want
		if want then set shuffle mode to songs
		if want and not shuffle enabled then
			play (some track of p) -- a station is playing: Music refuses the setting until the playlist plays
		else
			play p
		end if
		repeat 6 times
			if shuffle enabled is want then exit repeat
			delay 0.1
			set shuffle enabled to want
		end repeat
	end tell
end run`;
const CURRENT = `on run argv
	if application "Music" is not running then return ""
	tell application "Music"
		try
			if player state is stopped then return ""
			set p to current playlist
			set k to (special kind of p) as text
			if k is "Music" then return "songs " & persistent ID of p
			if k is not "none" then return ""
			return persistent ID of p
		on error
			return ""
		end try
	end tell
end run`;
const NOTIFY = 'on run argv\ndisplay notification (item 1 of argv) with title "Now playing"\nend run';

function attach({ send, run, log, dir, settings, cacheDir = path.join(os.homedir(), 'Library', 'Caches', 'com.gauraangmalik.musicandsound') }) {
  const keys = new Map(); // context -> { holdTimer }
  const stateFile = path.join(dir, 'playlist-state');
  const listFile = path.join(cacheDir, 'playlists.json');
  const artApp = path.join(__dirname, 'PlaylistArt.app');
  const osa = (script, args = [], timeoutMs) => run('/usr/bin/osascript', ['-', ...args], { input: script, timeoutMs });
  const running = () => run('/usr/bin/pgrep', ['-x', 'Music']).then(() => true, () => false);
  const norm = (s) => String(s || '').trim().toLowerCase();

  let list = [], listFor = '', notFound = [];
  try { ({ list, listFor } = JSON.parse(fs.readFileSync(listFile, 'utf8'))); } catch { /* none yet */ }
  const wanted = () => { const p = settings().playlists || {}; return JSON.stringify([p.order || [], p.shuffle || [], p.skip || []]); };

  /** The playlists of the cycle, from Music. Only call while Music runs (or on a press): it would start Music. */
  async function load() {
    const p = settings().playlists || {};
    const all = (await osa(LIST, [], 30000)).split(REC).map((r) => r.split(SEP)).filter((r) => PID.test(r[0] || ''))
      .map(([id, kind, cls, ...name]) => ({ id, kind, cls, name: kind === 'Music' ? 'Songs' : name.join(SEP) }));
    const order = (p.order || []).map(norm).filter(Boolean), shuffle = new Set((p.shuffle || []).map(norm)), skip = new Set((p.skip || []).map(norm));
    let picked;
    if (order.length) {
      picked = [];
      notFound = [];
      for (const w of order) {
        const hit = all.find((x) => norm(x.name) === w);
        if (!hit) notFound.push(w);
        else if (!picked.includes(hit)) picked.push(hit);
      }
    } else {
      notFound = [];
      picked = all.filter((x) => x.cls === 'user playlist' && (x.kind === 'none' || x.kind === 'Music') && !skip.has(norm(x.name)));
    }
    const counts = picked.length ? (await osa(COUNTS, picked.map((x) => x.id), 30000)).split(',').map(Number) : [];
    list = picked.filter((_, i) => counts[i] > 0).map((x) => ({ id: x.id, name: x.name.trim(), shuffle: shuffle.has(norm(x.name)) }));
    listFor = wanted();
    if (notFound.length) log('playlists not found in Music:', notFound.join(', '));
    try { await fsp.mkdir(cacheDir, { recursive: true }); await fsp.writeFile(listFile, JSON.stringify({ list, listFor })); } catch { /* only a cache */ }
    return list;
  }

  // ---------------------------------------------------------------- covers --
  const mem = new Map();
  const uri = (buf) => `data:image/jpeg;base64,${buf.toString('base64')}`;
  async function art(id, { fresh = false } = {}) {
    if (!PID.test(id || '')) return null;
    const jpg = path.join(cacheDir, `cover-${id}.jpg`);
    if (!fresh) {
      if (mem.has(id)) return mem.get(id);
      try { const u = uri(await fsp.readFile(jpg)); mem.set(id, u); return u; } catch { /* not drawn yet */ }
    }
    // Started with `open`, so macOS asks for Apple Music access in the helper's own name. It writes nothing if there is no cover.
    const out = path.join(cacheDir, `${id}.new.jpg`);
    try {
      await fsp.mkdir(cacheDir, { recursive: true });
      await fsp.rm(out, { force: true });
      await run('/usr/bin/open', ['-W', '-g', '-j', '-n', artApp, '--args', id, out, String(PX)]);
      await fsp.rename(out, jpg);
      const u = uri(await fsp.readFile(jpg)); mem.set(id, u); return u;
    } catch (e) { log('no playlist cover for', id, '- trying its albums:', e.code === 'ENOENT' ? 'none' : e.message); }
    if (!(await running())) return mem.get(id) || null;
    const prefix = path.join(cacheDir, `${id}.part`);
    try {
      const n = Number(await run('/usr/bin/osascript', [path.join(__dirname, 'extract-art.applescript'), id, prefix]));
      if (!(n > 0)) return null;
      await run('/usr/bin/osascript', ['-l', 'JavaScript', path.join(__dirname, 'compose-cover.js'), jpg, String(PX), ...Array.from({ length: n }, (_, i) => `${prefix}${i + 1}`)]);
      const u = uri(await fsp.readFile(jpg)); mem.set(id, u); return u;
    } catch (e) { log('cover failed for', id, '-', e.message); return mem.get(id) || null; }
    finally { for (let i = 1; i <= 4; i++) fsp.rm(`${prefix}${i}`, { force: true }).catch(() => {}); }
  }

  // ----------------------------------------------------------------- the key --
  const lastId = () => { try { const t = fs.readFileSync(stateFile, 'utf8').trim(); return PID.test(t) ? t : ''; } catch { return ''; } };
  async function current() {
    if (!(await running())) return lastId();
    let id = '';
    try { id = await osa(CURRENT); } catch (e) { log('current playlist not read:', e.message); }
    // An album played from the library also counts as Songs to Music: it is Songs only if this key started it.
    if (id.startsWith('songs ')) id = id.slice(6) === lastId() ? id.slice(6) : '';
    return PID.test(id) ? id : lastId();
  }
  let at = '', lastPress = 0, generation = 0, busy = false, again = false, playTimer = null;
  const nameOf = (id) => (list.find((p) => p.id === id) || {}).name || '';
  function paint(context, image, id) {
    send({ event: 'setImage', context, payload: { image: image || undefined, target: 0 } }); // undefined: the plugin's own picture
    send({ event: 'setTitle', context, payload: { title: image ? '' : nameOf(id), target: 0 } });
  }
  const showAll = (image, id) => { for (const c of keys.keys()) paint(c, image, id); };
  async function refresh(context) {
    const gen = generation;
    const id = at && Date.now() - lastPress < SETTLE_MS ? at : await current();
    if (gen !== generation) return;
    at = id;
    const image = await art(id);
    if (gen === generation && keys.has(context)) paint(context, image, id);
  }
  const refreshAll = () => Promise.all([...keys.keys()].map(refresh)).catch((e) => log('key not refreshed:', e.message));

  async function cycle(direction, context) {
    const now = Date.now(), burst = now - lastPress < BURST_MS;
    lastPress = now;
    generation += 1;
    try {
      if (!list.length || listFor !== wanted()) await load();
      if (!at) at = await current();
      let i = list.findIndex((p) => p.id === at);
      if (i < 0) i = list.findIndex((p) => p.id === lastId()); // playing something else: go on from this key's last one
      if (i < 0 && direction === 'prev') i = list.length;
      const next = list[(i + (direction === 'prev' ? -1 : 1) + list.length) % list.length];
      if (!next) throw new Error('no playlists to cycle through (see "playlists" in config.json)');
      at = next.id;
      const gen = generation;
      art(at).then((image) => { if (gen === generation) showAll(image, next.id); }); // the picture first, Music after
      clearTimeout(playTimer);
      playTimer = setTimeout(() => play(direction, context), burst ? QUIET_MS : 0); // quick presses: only where they end plays
    } catch (e) {
      log(`${direction} failed:`, e.message);
      send({ event: 'showAlert', context });
    }
  }
  async function play(direction, context) {
    if (busy) { again = true; return; }
    busy = true;
    try {
      do {
        again = false;
        const id = at, p = list.find((x) => x.id === id);
        await osa(PLAY, [id, String(!!(p && p.shuffle))]);
        fs.mkdirSync(dir, { recursive: true });
        fs.writeFileSync(stateFile, id);
        log(`${direction}: ${p ? p.name : id}`);
        if (p && settings().notify !== false && at === id) osa(NOTIFY, [p.name]).catch(() => {});
        if (!again) art(id, { fresh: true }).then((image) => { if (image && at === id) showAll(image, id); }); // in case the cover changed
      } while (again);
    } catch (e) {
      log(`${direction} failed:`, e.message);
      send({ event: 'showAlert', context });
      lastPress = 0;
      at = '';
    } finally { busy = false; }
  }

  return {
    show(context) { keys.set(context, keys.get(context) || {}); return refresh(context); },
    hide(context) { const k = keys.get(context); if (k) clearTimeout(k.holdTimer); keys.delete(context); },
    keyDown(context) {
      const k = keys.get(context) || {};
      clearTimeout(k.holdTimer);
      k.holdTimer = setTimeout(() => { k.holdTimer = null; cycle('prev', context); }, HOLD_MS);
      keys.set(context, k);
    },
    keyUp(context) {
      const k = keys.get(context);
      if (k && k.holdTimer) { clearTimeout(k.holdTimer); k.holdTimer = null; cycle('next', context); }
    },
    refreshAll,
    /** At start: the order and every cover, ready before they are needed. Only if Music is already open. */
    async prepare() {
      try {
        if (await running()) await load();
        for (const { id } of list) await art(id);
      } catch (e) { log('playlists not read:', e.message); }
    },
    list: load,
    missing: () => notFound,
  };
}
module.exports = { attach };
