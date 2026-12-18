'use strict';
// Sound knob: the Mac's own volume (1 point per click), through bin/volume (helpers/volume.swift). Push = mute.
// With Desk Sound running, tapping the screen moves the video, game or call between the laptop and the monitor (see
// route.js); the bright name is where it is.
const path = require('node:path');
const { spawn } = require('node:child_process');

function attach({ send, log, icons, route, file = path.join(__dirname, 'volume') }) {
  const on = new Set();
  let now = null, proc = null, fails = 0;
  function payload() {
    // While a video, game or call plays: its name, then Laptop and Monitor, the one it plays on bright. A tap moves it to the other.
    const m = route.main();
    const line = m ? { s1: { value: m.app, color: '#C4C9D0' }, s2: { value: 'Laptop', color: m.now === 'Laptop' ? '#FFFFFF' : '#4E535A' }, s3: { value: 'Monitor', color: m.now === 'Monitor' ? '#FFFFFF' : '#4E535A' } }
      : { s1: { value: '' }, s2: { value: '' }, s3: { value: '' } };
    if (!now || now.level == null) return { title: 'Sound', value: '—', icon: icons.on, indicator: { value: 0, bar_fill_c: '#454545' }, ...line };
    return { title: 'Sound', value: now.muted ? 'Muted' : `${now.level}%`, icon: now.muted ? icons.off : icons.on, indicator: { value: now.level, bar_fill_c: now.muted ? '#454545' : '#FFF' }, ...line };
  }
  const paint = (only) => { for (const context of only ? [only] : on) send({ event: 'setFeedback', context, payload: payload() }); };
  function start() {
    if (proc) return;
    const p = proc = spawn(file, [], { stdio: ['pipe', 'pipe', 'ignore'] });
    let text = '';
    p.stdin.on('error', () => {});
    p.stdout.setEncoding('utf8');
    p.stdout.on('data', (d) => {
      text += d;
      for (let i; (i = text.indexOf('\n')) >= 0;) { try { now = JSON.parse(text.slice(0, i)); fails = 0; paint(); } catch { /* half a line */ } text = text.slice(i + 1); }
    });
    const gone = (why) => {
      if (proc !== p) return;
      proc = null; now = null; fails += 1; paint();
      log(`volume helper ended (${why})`);
      if (fails < 6) setTimeout(() => { if (on.size) start(); }, 2000 * fails).unref();
    };
    p.on('error', (e) => gone(e.message));
    p.on('exit', (code, signal) => gone(signal || code));
  }
  const tell = (line, context) => { start(); if (!proc || !proc.stdin.writable) return send({ event: 'showAlert', context }); proc.stdin.write(`${line}\n`); };
  return {
    show(context) { on.add(context); send({ event: 'setFeedbackLayout', context, payload: { layout: 'layouts/sound.json' } }); start(); paint(context); },
    hide(context) { on.delete(context); },
    paint,
    turn(context, ticks) { if (ticks) tell(`turn ${ticks}`, context); },
    press(context) { tell('mute', context); },
    tap() { route.press('main'); },
    level: () => (now && !now.muted ? now.level : now ? 0 : null),
    stop() { const p = proc; proc = null; if (p) p.kill(); },
  };
}
module.exports = { attach };
