'use strict';
// Where sound is and where a tap would put it. Desk Sound decides both and writes them to state.json; a tap goes back
// as `press` in the same folder. One brain, so the screen never promises something other than what happens.
// Without Desk Sound there is no state.json: the knobs then show no places and a tap does nothing.
const fs = require('node:fs');
const path = require('node:path');

function attach({ dir: DIR, log, onChange }) {
  let state = {}, seen = '', timer = null;
  function read() {
    try {
      const t = fs.readFileSync(path.join(DIR, 'state.json'), 'utf8');
      if (t === seen) return;
      state = JSON.parse(t) || {};
      seen = t;
      onChange();
    } catch { /* being written, or Desk Sound isn't there: the next message brings it */ }
  }
  try {
    fs.mkdirSync(DIR, { recursive: true });
    fs.watch(DIR, { persistent: false }, (_, name) => { if (name && name !== 'state.json') return; clearTimeout(timer); timer = setTimeout(read, 30); }).on('error', (e) => log('sound route: not watching:', e.message));
  } catch (e) { log('sound route: not watching:', e.message); }
  read();
  return {
    music: () => state.music || null, // { now, next }
    main: () => state.main || null, // { app, now, next }
    press(what) {
      if (!state[what] || !state[what].next) return false;
      fs.writeFileSync(path.join(DIR, 'press'), `${what} ${Date.now() / 1000}`);
      log(`sound route: ${what} from ${state[what].now} to ${state[what].next}`);
      return true;
    },
  };
}
module.exports = { attach };
