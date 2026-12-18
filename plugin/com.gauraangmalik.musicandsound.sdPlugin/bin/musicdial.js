'use strict';
// Music knob: turn = your music level, 2 per click. Push = play / pause. Tap the screen = move the music to the other place
// shown (two places, so a second tap undoes it). The names under the level light up where the music plays.
// With your AirPlay speaker on and In Step running, the level goes to In Step (the file `level`), which sets the speaker to
// it and this Mac's part in step with it. Otherwise it is Music's own volume.
// Paused or stopped: the note is crossed out and the bar is grey.
const fs = require('node:fs');
const path = require('node:path');
const STEP = 2;
const LIT = '#FFFFFF', DIM = '#4E535A', NAMES = ['Speaker', 'Laptop', 'Monitor'];
const quote = (s) => `"${String(s).replace(/\\/g, '\\\\').replace(/"/g, '\\"')}"`;
const readScript = (speaker) => `if application "Music" is not running then return "off"
tell application "Music"
set b to false
${speaker ? `try\nset b to selected of AirPlay device ${quote(speaker)}\nend try` : ''}
return "" & sound volume & " " & (player state is playing or player state is fast forwarding or player state is rewinding) & " " & b
end tell`;
// Which speakers a place from Desk Sound plays on ("All three", "Laptop + Speaker", "Monitor", ...).
const speakers = (now) => (now === 'All three' ? NAMES : NAMES.filter((s) => (now || '').includes(s)));
const names = (lit, off = false) => Object.fromEntries(NAMES.map((n, i) => [`s${i + 1}`, { value: off ? '' : n, color: lit.includes(n) ? LIT : DIM }]));
const SET = 'on run a\nif application "Music" is not running then return "off"\ntell application "Music"\nset sound volume to ((item 1 of a) as integer)\nend tell\nreturn "ok"\nend run';

const TOGGLE = 'tell application "Music"\nset was to (player state is playing)\nplaypause\nreturn "" & (not was)\nend tell';

function attach({ send, run, log, icons, dir, settings = () => ({}), route = { music: () => null, press: () => false } }) {
  const yours = () => { try { const v = JSON.parse(fs.readFileSync(path.join(dir, 'balance.json'), 'utf8')).yours; return Number.isFinite(v) ? Math.round(v) : null; } catch { return null; } };
  const tell = (level) => { const f = path.join(dir, 'level'); fs.mkdirSync(dir, { recursive: true }); fs.writeFileSync(`${f}.tmp`, `${level} ${Date.now() / 1000}`); fs.renameSync(`${f}.tmp`, f); };
  let inStepAt = 0, inStepOn = false; // whether In Step runs, looked at most every 10 s
  const inStep = async () => { if (Date.now() - inStepAt > 10000) { inStepAt = Date.now(); inStepOn = await run('/usr/bin/pgrep', ['-x', 'InStep']).then(() => true, () => false); } return inStepOn; };
  const on = new Set();
  let level = null, playing = null, want = null, busy = false, turns = 0, freshAt = 0, waiting = 0, speakerOn = false;
  const osa = async (script, ...args) => (await run('/usr/bin/osascript', ['-e', script, ...args], { timeoutMs: 6000 })).trim();
  const payload = () => { const m = route.music(); return { ...look(), ...names(m && playing !== false ? speakers(m.now) : [], level == null) }; };
  const look = () => (level == null
    ? { title: 'Music', value: 'Off', icon: icons.off, indicator: { value: 0, bar_fill_c: '#454545' } }
    : { title: 'Music', value: `${level}%`, icon: playing === false ? icons.off : icons.on, indicator: { value: level, bar_fill_c: playing === false ? '#454545' : '#FFF' } });
  const paint = () => { for (const context of on) send({ event: 'setFeedback', context, payload: payload() }); };
  async function read() {
    if (busy || !on.size) return;
    const before = turns;
    let got = null, plays = null;
    let withSpeaker = false;
    try { const m = /^(\d+) (true|false) (true|false)$/.exec(await osa(readScript(settings().speaker))); if (m) { got = Number(m[1]); plays = m[2] === 'true'; withSpeaker = m[3] === 'true'; } } catch (e) { log('music knob: level not read:', e.message); }
    if (withSpeaker && await inStep()) got = yours() ?? got; // your level, also while the speaker is dipped under a voice
    else withSpeaker = false;
    if (busy || turns !== before) return;
    freshAt = Date.now();
    speakerOn = withSpeaker;
    if (got === level && plays === playing) return;
    level = got; playing = plays;
    paint();
  }
  async function turn(context, ticks) {
    if (!ticks) return;
    // The level may have been changed elsewhere (Music itself, In Step): look first, or a click would jump.
    if (!busy && (level == null || Date.now() - freshAt > 3000)) {
      waiting += ticks;
      if (waiting !== ticks) return; // a look is already on its way; it takes these clicks along
      await read();
      ticks = waiting;
      waiting = 0;
    } else if (waiting) { waiting += ticks; return; }
    turns += 1;
    freshAt = Date.now();
    if (level == null || !ticks) return; // Music is closed
    level = Math.max(0, Math.min(100, level + ticks * STEP));
    if (speakerOn) { // In Step sets both within about a third of a second
      paint();
      try { tell(level); } catch (e) { log('music knob: level not passed on:', e.message); send({ event: 'showAlert', context }); }
      return;
    }
    want = level;
    paint(); // at once; Music follows
    if (busy) return; // the running loop picks up the newest level
    busy = true;
    try {
      while (want != null) {
        const v = want;
        want = null;
        if ((await osa(SET, String(v))) === 'off') { level = null; want = null; paint(); }
      }
    } catch (e) {
      want = null;
      log('music knob: volume not set:', e.message);
      send({ event: 'showAlert', context });
    } finally { busy = false; }
  }
  async function playPause(context) {
    turns += 1; // a look already on its way is out of date
    try { playing = (await osa(TOGGLE)) === 'true'; paint(); log(`music knob: ${playing ? 'play' : 'pause'}`); setTimeout(read, 1500).unref(); } catch (e) { log('music knob: play/pause failed:', e.message); send({ event: 'showAlert', context }); }
  }
  return {
    show(context) { on.add(context); send({ event: 'setFeedbackLayout', context, payload: { layout: 'layouts/sound.json' } }); paint(); return read(); }, // the layout again, so a changed file is used
    hide(context) { on.delete(context); },
    read, turn, playPause, paint: () => paint(),
    press(context) { return playPause(context); },
    tap() { if (!route.press('music')) read(); },
    level: () => level,
  };
}
module.exports = { attach };
