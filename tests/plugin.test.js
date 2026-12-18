'use strict';
// The plugin's parts with stand-ins for Music, In Step, Desk Sound and Stream Deck. Run: node --test tests/
const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');

const BIN = path.join(__dirname, '..', 'plugin', 'com.gauraangmalik.musicandsound.sdPlugin', 'bin');
const tmp = () => fs.mkdtempSync(path.join(os.tmpdir(), 'musicandsound-'));
const wait = (ms = 30) => new Promise((r) => setTimeout(r, ms));
const lastFeedback = (sent, context) => sent.filter((m) => m.event === 'setFeedback' && m.context === context).pop().payload;
const noRoute = { music: () => null, main: () => null, press: () => false };

test('Desk Sound\'s places show on the knobs, and a tap goes back to it', async () => {
  const dir = tmp();
  fs.writeFileSync(path.join(dir, 'state.json'), JSON.stringify({ state: 'on', playing: true, music: { now: 'Speaker', next: 'Monitor' }, main: { app: 'Safari', now: 'Laptop', next: 'Monitor' } }));
  let changed = 0;
  const route = require(path.join(BIN, 'route.js')).attach({ dir, log: () => {}, onChange: () => { changed += 1; } });
  assert.equal(changed, 1);
  assert.deepEqual(route.main(), { app: 'Safari', now: 'Laptop', next: 'Monitor' });
  assert.equal(route.press('main'), true);
  assert.match(fs.readFileSync(path.join(dir, 'press'), 'utf8'), /^main \d+(\.\d+)?$/);
  assert.equal(route.press('nothing'), false);
});

test('Sound knob: the volume helper\'s level, the video\'s name, and where it plays', async () => {
  const dir = tmp(), fake = path.join(dir, 'volume');
  fs.writeFileSync(fake, '#!/bin/sh\necho \'{"level":37,"muted":false,"name":"MacBook Pro Speakers"}\'\nexec cat >/dev/null\n', { mode: 0o755 });
  const sent = [];
  const route = { ...noRoute, main: () => ({ app: 'Safari', now: 'Laptop', next: 'Monitor' }) };
  const sound = require(path.join(BIN, 'sounddial.js')).attach({ send: (m) => sent.push(m), log: () => {}, icons: {}, route, file: fake });
  sound.show('k');
  await wait(300);
  const p = lastFeedback(sent, 'k');
  assert.equal(p.value, '37%');
  assert.equal(p.s1.value, 'Safari');
  assert.deepEqual([p.s2.value, p.s2.color, p.s3.value, p.s3.color], ['Laptop', '#FFFFFF', 'Monitor', '#4E535A']);
  sound.hide('k');
  sound.stop();
});

test('Music knob without In Step: turns Music\'s own volume', async () => {
  const dir = tmp(), sent = [], calls = [];
  const run = async (cmd, args) => {
    calls.push([cmd, ...args]);
    if (cmd.endsWith('pgrep')) throw new Error('not running');
    const script = args[1];
    if (script.includes('set sound volume')) return 'ok';
    return '40 true false';
  };
  const music = require(path.join(BIN, 'musicdial.js')).attach({ send: (m) => sent.push(m), run, log: () => {}, icons: {}, dir, settings: () => ({ speaker: 'Kitchen' }), route: noRoute });
  await music.show('m');
  assert.equal(lastFeedback(sent, 'm').value, '40%');
  assert.ok(calls.some((c) => c[2].includes('AirPlay device "Kitchen"')), 'asks Music about the speaker named in the settings');
  await music.turn('m', 3);
  await wait();
  assert.equal(lastFeedback(sent, 'm').value, '46%');
  const set = calls.find((c) => c[2].includes('set sound volume'));
  assert.equal(set[3], '46');
});

test('Music knob with the speaker on and In Step running: your level goes to In Step', async () => {
  const dir = tmp(), sent = [];
  fs.writeFileSync(path.join(dir, 'balance.json'), JSON.stringify({ yours: 30 }));
  const run = async (cmd) => (cmd.endsWith('pgrep') ? '123' : '55 true true');
  const route = { ...noRoute, music: () => ({ now: 'Laptop + Speaker', next: 'All three' }) };
  const music = require(path.join(BIN, 'musicdial.js')).attach({ send: (m) => sent.push(m), run, log: () => {}, icons: {}, dir, settings: () => ({ speaker: 'Kitchen' }), route });
  await music.show('m');
  let p = lastFeedback(sent, 'm');
  assert.equal(p.value, '30%', 'your level, not the dipped speaker');
  assert.deepEqual([p.s1.value, p.s1.color, p.s2.color, p.s3.color], ['Speaker', '#FFFFFF', '#FFFFFF', '#4E535A']);
  await music.turn('m', 2);
  p = lastFeedback(sent, 'm');
  assert.equal(p.value, '34%');
  assert.match(fs.readFileSync(path.join(dir, 'level'), 'utf8'), /^34 \d/);
});

test('Music knob with a quote in the speaker\'s name stays valid AppleScript', async () => {
  const calls = [];
  const run = async (cmd, args) => { calls.push(args); if (cmd.endsWith('pgrep')) throw new Error('no'); return 'off'; };
  const music = require(path.join(BIN, 'musicdial.js')).attach({ send: () => {}, run, log: () => {}, icons: {}, dir: tmp(), settings: () => ({ speaker: 'Sam\'s "Den"' }), route: noRoute });
  await music.show('m');
  assert.ok(calls[0][1].includes('AirPlay device "Sam\'s \\"Den\\""'));
});

// A stand-in Music library for the playlist key.
const LIBRARY = [
  ['A1A1A1A1A1A1A1A1', 'Music', 'library playlist', 'Library'],
  ['B2B2B2B2B2B2B2B2', 'none', 'user playlist', 'Focus'],
  ['C3C3C3C3C3C3C3C3', 'none', 'user playlist', '  Evening '],
  ['D4D4D4D4D4D4D4D4', 'none', 'user playlist', 'Empty one'],
  ['E5E5E5E5E5E5E5E5', 'none', 'folder playlist', 'A folder'],
  ['F6F6F6F6F6F6F6F6', 'Music', 'user playlist', 'Music'],
];
function fakeMusic() {
  const played = [];
  const run = async (cmd, args, { input = '' } = {}) => {
    if (cmd.endsWith('pgrep')) return '1';
    if (input.includes('persistent ID of every playlist')) return LIBRARY.map((r) => r.join(String.fromCharCode(31))).join(String.fromCharCode(30));
    if (input.includes('count of tracks')) return args.slice(1).map((id) => (id.startsWith('D4') ? '0' : '12')).join(',');
    if (input.includes('play p')) { played.push(args.slice(1)); return ''; }
    if (input.includes('current playlist')) return '';
    if (input.includes('display notification')) return '';
    throw new Error(`unexpected: ${cmd} ${args.join(' ')}`);
  };
  return { run, played };
}

test('Playlist key: your order, with shuffle, names that match nothing reported', async () => {
  const { run } = fakeMusic();
  const settings = () => ({ playlists: { order: ['evening', 'Songs', 'Nope', 'Focus'], shuffle: ['songs'] } });
  const keys = require(path.join(BIN, 'playlists.js')).attach({ send: () => {}, run, log: () => {}, dir: tmp(), settings, cacheDir: tmp() });
  const list = await keys.list();
  assert.deepEqual(list.map((p) => [p.name, p.shuffle]), [['Evening', false], ['Songs', true], ['Focus', false]]);
  assert.deepEqual(keys.missing(), ['nope']);
});

test('Playlist key: no order set means your own playlists and Songs, minus skipped and empty ones', async () => {
  const { run } = fakeMusic();
  const keys = require(path.join(BIN, 'playlists.js')).attach({ send: () => {}, run, log: () => {}, dir: tmp(), settings: () => ({ playlists: { skip: ['focus'] } }), cacheDir: tmp() });
  const list = await keys.list();
  assert.deepEqual(list.map((p) => p.name), ['Evening', 'Songs']);
});

test('Playlist key: tap plays the next one, hold the previous one, and it remembers where it is', async () => {
  const { run, played } = fakeMusic();
  const dir = tmp(), sent = [];
  const keys = require(path.join(BIN, 'playlists.js')).attach({ send: (m) => sent.push(m), run, log: () => {}, dir, settings: () => ({ notify: false, playlists: { order: ['Focus', 'Evening'] } }), cacheDir: tmp() });
  await keys.show('p');
  keys.keyDown('p'); keys.keyUp('p'); // tap
  await wait(100);
  assert.deepEqual(played.pop(), ['B2B2B2B2B2B2B2B2', 'false']);
  assert.equal(fs.readFileSync(path.join(dir, 'playlist-state'), 'utf8'), 'B2B2B2B2B2B2B2B2');
  await wait(700);
  keys.keyDown('p'); await wait(650); keys.keyUp('p'); // hold
  await wait(100);
  assert.deepEqual(played.pop(), ['C3C3C3C3C3C3C3C3', 'false'], 'from Focus back to Evening (it wraps around)');
  assert.ok(sent.some((m) => m.event === 'setTitle' && m.payload.title === 'Evening'), 'no cover: the name shows instead');
  keys.hide('p');
});
