// MiniGroove の画面。YouTube の公式の埋め込みプレイヤー（IFrame Player API）を操作する。
//
// YouTube の決まり（AGENTS.md の「守ること」）:
//   - プレイヤーは 200×200 px 以上で、上に何も重ねない。見えないプレイヤーで鳴らさない。
//   - プレイヤーの中の見た目や広告には手を加えない。操作は、公式の API だけで行う。
'use strict';

const { invoke } = window.__TAURI__.core;
const { listen } = window.__TAURI__.event;
const appWindow = window.__TAURI__.window.getCurrentWindow();

// 見本のジャンル。2026-12-31 に、埋め込みプレイヤーで再生できることを確かめた（docs/plans/archive/stage-1.md）。
const SAMPLE_GENRES = [
  { name: 'ジャズ', url: 'https://www.youtube.com/playlist?list=PL9AD6QH-F-pe2c2zWxQ47FdlXMOWyGF5j' },
  { name: 'アンビエント', url: 'https://www.youtube.com/playlist?list=PLQ_PIlf6OzqIenK8909431Fp88GwI2oyL' },
  { name: 'クラシック', url: 'https://www.youtube.com/playlist?list=PLcGkkXtask_eI44NtdwwcJ2Zxh1miU9Qh' },
  { name: 'ボサノバ', url: 'https://www.youtube.com/playlist?list=PL4rMRYQqgMzcit8CCszjyRuHK1Ijh7xUA' },
  { name: 'カフェ音楽', url: 'https://www.youtube.com/playlist?list=PLYyJCobshLZmXDsmbI2E2TveZtVQOi0Gq' },
];

const STORE_KEY = 'minigroove.v1';
// プレイリストを渡してから、この時間たっても始まらなければ、鳴らせないと見なす。
const START_TIMEOUT_MS = 20000;
// プレイリストの中で、鳴らせない動画がこの数だけ続いたら、あきらめる。
const MAX_SKIPS = 3;
// プレイヤーの状態の番号。名前を YT にしてはいけない（YouTube の API が同じ名前の変数を作るので、ぶつかって API が読み込めなくなる）。
const PLAYER_STATE = { UNSTARTED: -1, ENDED: 0, PLAYING: 1, PAUSED: 2, BUFFERING: 3, CUED: 5 };

const el = {
  presets: document.getElementById('presets'),
  shuffle: document.getElementById('shuffle'),
  repeat: document.getElementById('repeat'),
  knob: document.getElementById('knob'),
  volumeText: document.getElementById('volume-text'),
  status: document.getElementById('status'),
  settings: document.getElementById('settings'),
  addGenre: document.getElementById('add-genre'),
  footControls: document.getElementById('foot-controls'),
  footForm: document.getElementById('foot-form'),
  formName: document.getElementById('form-name'),
  formUrl: document.getElementById('form-url'),
  formCancel: document.getElementById('form-cancel'),
};

// ---------- 覚えておくこと ----------

const state = loadState();

function loadState() {
  const fallback = { genres: SAMPLE_GENRES.map((g) => ({ ...g })), current: 0, shuffle: true, repeat: true, volume: 50 };
  let saved = null;
  try { saved = JSON.parse(localStorage.getItem(STORE_KEY)); } catch { /* 読めなければ、最初の設定にする */ }
  if (!saved || typeof saved !== 'object') return fallback;
  const genres = Array.isArray(saved.genres)
    ? saved.genres.filter((g) => g && typeof g.name === 'string' && typeof g.url === 'string').map((g) => ({ name: g.name, url: g.url }))
    : fallback.genres;
  const volume = Number.isFinite(saved.volume) ? Math.min(100, Math.max(0, Math.round(saved.volume))) : fallback.volume;
  const current = Number.isInteger(saved.current) && saved.current >= 0 && saved.current < genres.length ? saved.current : 0;
  return { genres, current, shuffle: saved.shuffle !== false, repeat: saved.repeat !== false, volume };
}

function saveState() {
  try { localStorage.setItem(STORE_KEY, JSON.stringify(state)); } catch { /* 保存できなくても、動きは続ける */ }
}

// ---------- 開発のときの記録（--log を付けたときだけ、ファイルに書かれる） ----------

const startedAt = Date.now();
function debug(text) {
  invoke('debug_log', { line: `${((Date.now() - startedAt) / 1000).toFixed(1)}s ${text}` }).catch(() => {});
}

// ---------- YouTube の URL を読む ----------

/** プレイリストなら { list }、動画やライブ配信なら { video } を返す。YouTube の URL でなければ null。 */
function parseSource(text) {
  let url;
  let typed = String(text).trim();
  // 「youtube.com/...」のように https:// を省いた形も読む。
  if (typed && !/^https?:\/\//i.test(typed)) typed = `https://${typed}`;
  try { url = new URL(typed); } catch { return null; }
  const host = url.hostname.replace(/^(www|m|music)\./, '');
  if (host === 'youtu.be') {
    const id = url.pathname.slice(1);
    return id ? { video: id } : null;
  }
  if (host !== 'youtube.com') return null;
  const list = url.searchParams.get('list');
  if (list) return { list };
  const video = url.searchParams.get('v');
  if (video) return { video };
  const path = url.pathname.match(/^\/(live|embed|shorts)\/([\w-]{6,})/);
  return path ? { video: path[2] } : null;
}

// ---------- プレイヤー ----------
//
// ジャンルを切り替えるたびに、プレイヤーを作り直す。同じプレイヤーに次のプレイリストを渡す方法
// （cuePlaylist / loadPlaylist）だと、「準備ができた」の知らせが来た時点で、中身がまだ前のプレイリストの
// ままのことがあり、1 つ前に選んだ物が鳴ってしまった（2026-12-31 に確かめた）。

let apiReady = false;
let player = null;
// プレイヤーが使えるようになった（作り直している間は false）。
let playerReady = false;
// プレイヤーを作り直すたびに増やす。前のプレイヤーからの知らせを捨てるため。
let generation = 0;
// いま鳴らそうとしている物。{ list } か { video }。
let source = null;
let startTimer = 0;
let playlistTimer = 0;
let skips = 0;
// 窓が隠れたので止めた。窓が出たら、続きを鳴らす。
let resumeOnShow = false;
let windowVisible = true;
// 鳴らせなかったジャンルの番号。
let badIndex = -1;

function loadYouTubeApi() {
  window.onYouTubeIframeAPIReady = () => {
    debug('API ready');
    apiReady = true;
    if (playStatus.startsWith('No connection')) setStatus('');
    selectGenre(state.current);
  };
  const script = document.createElement('script');
  script.src = 'https://www.youtube.com/iframe_api';
  script.onerror = () => {
    debug('API script failed');
    setStatus('No connection to YouTube. Retrying…');
    script.remove();
    setTimeout(loadYouTubeApi, 10000);
  };
  document.head.appendChild(script);
}

function destroyPlayer() {
  generation += 1;
  playerReady = false;
  clearTimeout(startTimer);
  clearInterval(playlistTimer);
  if (player) {
    try { player.destroy(); } catch { /* 作りかけのプレイヤーは、消せないことがある */ }
    player = null;
  }
}

/** いまの source のプレイヤーを作る。 */
function createPlayer() {
  const mine = generation;
  const options = {
    width: 384,
    height: 216,
    playerVars: { playsinline: 1, rel: 0 },
    events: {
      onReady: () => { if (mine === generation) onPlayerReady(); },
      onStateChange: (event) => { if (mine === generation) onPlayerState(event.data); },
      onError: (event) => { if (mine === generation) onPlayerError(event.data); },
    },
  };
  // プレイリストのときは、動画の ID の欄を付けない（空の値を入れると、プレイヤーの準備が終わらない）。
  if (source.list) Object.assign(options.playerVars, { listType: 'playlist', list: source.list });
  else options.videoId = source.video;
  player = new window.YT.Player('player', options);
}

function onPlayerReady() {
  playerReady = true;
  debug('player ready');
  player.setVolume(state.volume);
  if (!source.list) {
    startPlayback();
    return;
  }
  // プレイリストの中身が届くのを待ってから、シャッフルを伝えて鳴らす。
  const mine = generation;
  playlistTimer = setInterval(() => {
    if (mine !== generation) return;
    const count = (player.getPlaylist() || []).length;
    if (!count) return;
    clearInterval(playlistTimer);
    debug(`playlist ready len=${count}`);
    startPlayback();
  }, 100);
}

/** 鳴らし始める。シャッフルと繰り返しは、ここでプレイヤーに伝える。 */
function startPlayback() {
  if (!windowVisible) {
    // 窓が見えていない間は鳴らさない。窓が出たときに始める。
    resumeOnShow = true;
    return;
  }
  if (source.list) {
    player.setLoop(state.repeat);
    player.setShuffle(state.shuffle);
    // シャッフルのときは、混ぜた後の先頭から鳴らす（いつも同じ曲から始まらないように）。
    if (state.shuffle) player.playVideoAt(0); else player.playVideo();
  } else {
    player.playVideo();
  }
}

function onPlayerState(s) {
  debug(`state ${s}`);
  if (s === PLAYER_STATE.PLAYING) {
    clearTimeout(startTimer);
    skips = 0;
    if (badIndex === state.current) { badIndex = -1; setStatus(''); renderPresets(); }
    const data = player.getVideoData ? player.getVideoData() : {};
    debug(`playing video=${data.video_id} title=${JSON.stringify(data.title || '')} index=${player.getPlaylistIndex()} volume=${player.getVolume()}`);
    // 窓が見えていない間に始まってしまったら、止める。
    if (!windowVisible) pauseForHide();
  } else if (s === PLAYER_STATE.ENDED && source.video && state.repeat) {
    // 動画 1 本のジャンルの繰り返し。プレイリストの繰り返しは、プレイヤーが行う。
    player.seekTo(0, true);
    player.playVideo();
  }
}

function onPlayerError(code) {
  debug(`error ${code}`);
  // プレイリストの中の 1 本だけが鳴らせない（消えた・埋め込みが許されていない）ときは、次へ進む。
  // プレイリストの中身が空のまま（プレイリストそのものが無い・見られない）なら、進む先が無いので、すぐ知らせる。
  const skippable = code === 100 || code === 101 || code === 150;
  const hasList = playerReady && (player.getPlaylist() || []).length > 0;
  if (source.list && hasList && skippable && skips < MAX_SKIPS) {
    skips += 1;
    player.nextVideo();
    return;
  }
  markBad(`Can't play “${currentName()}” (YouTube error ${code}).`);
}

function markBad(message) {
  clearTimeout(startTimer);
  clearInterval(playlistTimer);
  badIndex = state.current;
  setStatus(message);
  renderPresets();
}

function currentName() {
  const genre = state.genres[state.current];
  return genre ? genre.name : '';
}

/** ジャンルを選んで、鳴らす。 */
function selectGenre(index) {
  if (!state.genres[index]) return;
  state.current = index;
  saveState();
  badIndex = -1;
  skips = 0;
  resumeOnShow = false;
  setStatus('');
  renderPresets();
  syncTray();
  if (!apiReady) return;

  // 前のジャンルは、ここで止まる（プレイヤーごと消す）。
  destroyPlayer();
  source = parseSource(state.genres[index].url);
  debug(`select ${index} ${JSON.stringify(source)}`);
  if (!source) {
    markBad(`Can't play “${currentName()}”. It is not a YouTube URL.`);
    return;
  }
  const mine = generation;
  startTimer = setTimeout(() => {
    if (mine !== generation) return;
    debug('start timeout');
    markBad(`Can't play “${currentName()}”. It did not start.`);
  }, START_TIMEOUT_MS);
  createPlayer();
}

// ---------- 窓が隠れたら止める・出たら続きを鳴らす ----------

function pauseForHide() {
  if (!playerReady) return;
  const s = player.getPlayerState();
  if (s === PLAYER_STATE.PLAYING || s === PLAYER_STATE.BUFFERING) {
    resumeOnShow = true;
    player.pauseVideo();
    debug('paused: window hidden');
  }
}

function onWindowVisible(visible) {
  windowVisible = visible;
  if (!visible) {
    pauseForHide();
  } else if (resumeOnShow && playerReady) {
    resumeOnShow = false;
    // まだ 1 度も鳴らしていなければ、ここで始める。止めていたのなら、続きを鳴らす。
    if (player.getPlayerState() === PLAYER_STATE.PAUSED) player.playVideo(); else startPlayback();
    debug('resumed: window shown');
  }
}

// ---------- 画面 ----------

// いちばん下の行の知らせ。入力の欄の知らせ（formError）があれば、そちらを先に出す。
let playStatus = '';
let formError = '';

function renderStatus() {
  const text = formError || playStatus;
  el.status.textContent = text;
  el.status.title = text;
}

function setStatus(text) {
  playStatus = text;
  renderStatus();
}

function setFormError(text) {
  formError = text;
  renderStatus();
}

function renderPresets() {
  el.presets.textContent = '';
  document.body.classList.toggle('empty', state.genres.length === 0);
  document.body.classList.toggle('editing', editing);
  el.presets.setAttribute('role', editing ? 'list' : 'listbox');
  el.settings.classList.toggle('on', editing);
  el.settings.setAttribute('aria-pressed', String(editing));
  if (!state.genres.length) {
    const none = document.createElement('div');
    none.className = 'none';
    none.textContent = 'The genre list is empty.';
    el.presets.appendChild(none);
    return;
  }
  state.genres.forEach((genre, index) => {
    const row = editing ? editRow(genre, index) : playRow(genre, index);
    el.presets.appendChild(row);
    if (!editing && index === state.current) row.scrollIntoView({ block: 'nearest' });
  });
}

/** ふだんの行: 押すと、そのジャンルを鳴らす。 */
function playRow(genre, index) {
  const button = document.createElement('button');
  button.className = 'preset' + (index === state.current ? ' on' : '') + (index === badIndex ? ' bad' : '');
  button.title = genre.name;
  button.setAttribute('role', 'option');
  button.setAttribute('aria-selected', String(index === state.current));
  const led = document.createElement('span');
  led.className = 'led';
  const name = document.createElement('span');
  name.className = 'name';
  name.textContent = genre.name;
  button.append(led, name);
  button.addEventListener('click', () => selectGenre(index));
  return button;
}

// ---------- 設定（ジャンルを足す・直す・消す・並べ替える） ----------
//
// 別の画面にはしない。鳴っている間はプレイヤーを隠せないので、同じ窓の中で、右の一覧と下の帯を変える。

// 歯車が入っている（右の一覧が、直す形になっている）。
let editing = false;
// 名前と URL の欄が出ている。{ genre } の genre は、直しているジャンル。足すときは null。
let form = null;
// 「消す？」を聞いているジャンル。
let confirming = null;

const ICONS = {
  grip: 'M5 8h14M5 12h14M5 16h14',
  pencil: 'M4 20l1-4L16.5 4.5a1.8 1.8 0 0 1 2.6 0l.4.4a1.8 1.8 0 0 1 0 2.6L8 19zM14.5 6.5l3 3',
  x: 'M6 6l12 12M18 6L6 18',
};

function icon(name) {
  const svg = document.createElementNS('http://www.w3.org/2000/svg', 'svg');
  svg.setAttribute('viewBox', '0 0 24 24');
  svg.setAttribute('aria-hidden', 'true');
  const path = document.createElementNS('http://www.w3.org/2000/svg', 'path');
  path.setAttribute('d', ICONS[name]);
  svg.appendChild(path);
  return svg;
}

function smallButton(className, label, content) {
  const button = document.createElement('button');
  button.type = 'button';
  button.className = className;
  button.title = label;
  button.setAttribute('aria-label', label);
  button.append(content);
  return button;
}

/** 設定のときの行: 並べ替えのつまみ・名前・直す・消す。 */
function editRow(genre, index) {
  const row = document.createElement('div');
  row.setAttribute('role', 'listitem');
  const name = document.createElement('span');
  name.className = 'name';

  if (confirming === genre) {
    row.className = 'preset edit confirm';
    name.textContent = `Delete “${genre.name}”?`;
    name.title = name.textContent;
    const yes = smallButton('word danger', 'Delete this genre', 'YES');
    yes.addEventListener('click', () => deleteGenre(genre));
    const no = smallButton('word', 'Keep this genre', 'NO');
    no.addEventListener('click', () => { confirming = null; renderPresets(); });
    row.append(name, yes, no);
    return row;
  }

  row.className = 'preset edit' + (index === state.current ? ' on' : '') + (form && form.genre === genre ? ' target' : '');
  name.textContent = genre.name;
  name.title = `${genre.name}\n${genre.url}`;
  const grip = smallButton('grip', `Move “${genre.name}” (drag, or use the up and down arrow keys)`, icon('grip'));
  grip.addEventListener('pointerdown', (event) => startReorder(event, row));
  grip.addEventListener('keydown', (event) => {
    const step = { ArrowUp: -1, ArrowDown: 1 }[event.key];
    if (!step) return;
    event.preventDefault();
    const from = state.genres.indexOf(genre);
    if (!moveGenre(from, from + step)) return;
    commitGenres();
    const moved = el.presets.children[from + step];
    if (moved) { moved.querySelector('.grip').focus(); moved.scrollIntoView({ block: 'nearest' }); }
  });
  const edit = smallButton('mini', `Edit “${genre.name}”`, icon('pencil'));
  edit.addEventListener('click', () => openForm(genre));
  const remove = smallButton('mini', `Delete “${genre.name}”`, icon('x'));
  remove.addEventListener('click', () => { confirming = genre; renderPresets(); });
  row.append(grip, name, edit, remove);
  return row;
}

/** 一覧の中で、ジャンルを動かす。いまのジャンルと、赤いランプのジャンルは、同じ物を指したままにする。 */
function moveGenre(from, to) {
  if (from === to || from < 0 || to < 0 || from >= state.genres.length || to >= state.genres.length) return false;
  const current = state.genres[state.current];
  const bad = state.genres[badIndex];
  const [genre] = state.genres.splice(from, 1);
  state.genres.splice(to, 0, genre);
  state.current = Math.max(0, state.genres.indexOf(current));
  badIndex = bad ? state.genres.indexOf(bad) : -1;
  return true;
}

/** ジャンルの一覧を変えた後: 保存し、一覧とタスクトレイのメニューを作り直す。曲は止めない。 */
function commitGenres() {
  saveState();
  renderPresets();
  syncTray();
}

// つまみをドラッグして並べ替える。
//
// ポインタをつかんだままにする（setPointerCapture）。それでも、ポインタがプレイヤー（YouTube の枠）の上にある間は、
// 出来事がこちらに届かないことがある（自動の操作で確かめた。2026-12-31）。そこで離されると「離した」が届かないので、
//   - 動かすたびに保存する（終わりを待たない）
//   - 次に届いた出来事でボタンが上がっていたら、そこで終える
// プレイヤーの上に、出来事を受けるための見えない板を重ねることはしない（YouTube の決まり: プレイヤーを隠さない）。
function startReorder(event, row) {
  if (event.button !== 0) return;
  event.preventDefault();
  const grip = event.currentTarget;
  try { grip.setPointerCapture(event.pointerId); } catch { /* つかめなくても、つまみの上では動く */ }
  row.classList.add('dragging');
  let moved = false;
  let done = false;
  const move = (e) => {
    const rows = [...el.presets.children];
    const from = rows.indexOf(row);
    const box = el.presets.getBoundingClientRect();
    let to = from;
    if (e.clientY < box.top) to = from - 1;
    else if (e.clientY > box.bottom) to = from + 1;
    else {
      const over = rows.findIndex((r) => { const rect = r.getBoundingClientRect(); return e.clientY >= rect.top && e.clientY < rect.bottom; });
      if (over >= 0) to = over;
    }
    if (!moveGenre(from, to)) return;
    moved = true;
    saveState();
    // つかんでいる行そのものは動かさない（動かすと、つかんだポインタが外れる）。間の行を、反対側へ送る。
    if (to > from) for (let i = from + 1; i <= to; i += 1) el.presets.insertBefore(rows[i], row);
    else for (let i = from - 1; i >= to; i -= 1) el.presets.insertBefore(rows[i], row.nextSibling);
    row.scrollIntoView({ block: 'nearest' });
  };
  const end = () => {
    if (done) return;
    done = true;
    grip.removeEventListener('pointermove', move);
    grip.removeEventListener('pointerup', end);
    grip.removeEventListener('pointercancel', end);
    grip.removeEventListener('lostpointercapture', end);
    document.removeEventListener('pointermove', watch, true);
    if (moved) { debug(`reorder ${JSON.stringify(state.genres.map((g) => g.name))}`); commitGenres(); } else renderPresets();
  };
  const watch = (e) => { if (e.buttons === 0) end(); };
  grip.addEventListener('pointermove', move);
  grip.addEventListener('pointerup', end);
  grip.addEventListener('pointercancel', end);
  grip.addEventListener('lostpointercapture', end);
  document.addEventListener('pointermove', watch, true);
}

function deleteGenre(genre) {
  const index = state.genres.indexOf(genre);
  if (index < 0) return;
  const wasCurrent = index === state.current;
  const current = state.genres[state.current];
  const bad = state.genres[badIndex];
  state.genres.splice(index, 1);
  confirming = null;
  if (form && form.genre === genre) closeForm();
  debug(`delete ${index} ${JSON.stringify(genre.name)}`);
  if (!state.genres.length) {
    // 1 つも無くなった: 曲を止めて、プレイヤーを置かない。
    destroyPlayer();
    source = null;
    state.current = 0;
    badIndex = -1;
    setStatus('');
    commitGenres();
  } else if (wasCurrent) {
    // 鳴っているジャンルを消した: 同じ場所に来た次のジャンル（最後だったら 1 つ前）を鳴らす。
    selectGenre(Math.min(index, state.genres.length - 1));
  } else {
    state.current = state.genres.indexOf(current);
    badIndex = bad && bad !== genre ? state.genres.indexOf(bad) : -1;
    commitGenres();
  }
}

/** 名前と URL の欄を出す。genre を渡すと直す、null なら足す。 */
function openForm(genre) {
  form = { genre };
  confirming = null;
  el.formName.value = genre ? genre.name : '';
  el.formUrl.value = genre ? genre.url : '';
  el.footControls.hidden = true;
  el.footForm.hidden = false;
  setFormError('');
  renderPresets();
  el.formName.focus();
  el.formName.select();
}

function closeForm() {
  form = null;
  el.footForm.hidden = true;
  el.footControls.hidden = false;
  setFormError('');
}

function saveForm() {
  if (!form) return;
  const name = el.formName.value.trim();
  const url = el.formUrl.value.trim();
  if (!name) {
    setFormError('Enter a name.');
    el.formName.focus();
    return;
  }
  if (!parseSource(url)) {
    setFormError('Enter the URL of a YouTube playlist, video or live stream.');
    el.formUrl.focus();
    return;
  }
  const genre = form.genre;
  closeForm();
  if (!genre) {
    state.genres.push({ name, url });
    debug(`add ${JSON.stringify(name)}`);
    // 最初の 1 つなら、すぐ鳴らす。
    if (state.genres.length === 1) { selectGenre(0); return; }
    commitGenres();
    el.presets.lastElementChild.scrollIntoView({ block: 'nearest' });
    return;
  }
  const index = state.genres.indexOf(genre);
  const replay = index === state.current && (genre.url !== url || badIndex === index);
  genre.name = name;
  genre.url = url;
  debug(`edit ${index} ${JSON.stringify(name)}`);
  // 鳴っているジャンルの URL を直したら、鳴らし直す。名前だけなら、曲は止めない。
  if (replay) selectGenre(index); else commitGenres();
}

el.settings.addEventListener('click', () => {
  editing = !editing;
  confirming = null;
  renderPresets();
});
el.addGenre.addEventListener('click', () => openForm(null));
el.footForm.addEventListener('submit', (event) => { event.preventDefault(); saveForm(); });
el.formCancel.addEventListener('click', () => { closeForm(); renderPresets(); });
for (const input of [el.formName, el.formUrl]) input.addEventListener('input', () => { if (formError) setFormError(''); });

// Esc: 欄を閉じる → 「消す？」をやめる → 設定を終える、の順に 1 つずつ戻る。
document.addEventListener('keydown', (event) => {
  if (event.key !== 'Escape') return;
  if (form) closeForm();
  else if (confirming) confirming = null;
  else if (editing) editing = false;
  else return;
  event.preventDefault();
  renderPresets();
});

function renderToggles() {
  for (const [button, on] of [[el.shuffle, state.shuffle], [el.repeat, state.repeat]]) {
    button.classList.toggle('on', on);
    button.setAttribute('aria-pressed', String(on));
  }
}

function renderVolume() {
  // 0〜100% を、ツマミの -135°〜+135° に当てる。
  el.knob.style.setProperty('--angle', `${-135 + state.volume * 2.7}deg`);
  el.knob.setAttribute('aria-valuenow', String(state.volume));
  el.volumeText.textContent = `${state.volume}%`;
}

function syncTray() {
  invoke('set_tray_genres', { names: state.genres.map((g) => g.name), current: state.current }).catch(() => {});
}

// 自分で音量を変えた直後は、プレイヤーから読み戻さない（古い値が返ることがあるため）。
let volumeSetAt = 0;
let draggingKnob = false;

function setVolume(value) {
  const volume = Math.min(100, Math.max(0, Math.round(value)));
  if (volume === state.volume) return;
  state.volume = volume;
  volumeSetAt = Date.now();
  renderVolume();
  saveState();
  if (playerReady) {
    player.setVolume(volume);
    if (volume > 0 && player.isMuted()) player.unMute();
  }
}

el.shuffle.addEventListener('click', () => {
  state.shuffle = !state.shuffle;
  saveState();
  renderToggles();
  if (playerReady && source && source.list) player.setShuffle(state.shuffle);
  debug(`shuffle ${state.shuffle}`);
});

el.repeat.addEventListener('click', () => {
  state.repeat = !state.repeat;
  saveState();
  renderToggles();
  if (playerReady && source && source.list) player.setLoop(state.repeat);
  debug(`repeat ${state.repeat}`);
});

// 音量のツマミ: 上下にドラッグ、ホイール、矢印キー。
el.knob.addEventListener('pointerdown', (event) => {
  draggingKnob = true;
  try { el.knob.setPointerCapture(event.pointerId); } catch { /* つかめなくても、ツマミの上では動く */ }
  const startY = event.clientY;
  const startVolume = state.volume;
  const move = (e) => setVolume(startVolume + (startY - e.clientY) * (e.shiftKey ? 0.25 : 1));
  const end = () => {
    draggingKnob = false;
    el.knob.removeEventListener('pointermove', move);
    el.knob.removeEventListener('pointerup', end);
    el.knob.removeEventListener('pointercancel', end);
    el.knob.removeEventListener('lostpointercapture', end);
    document.removeEventListener('pointermove', watch, true);
  };
  // 「離した」が届かなかったとき（プレイヤーの上で離した、など）は、次に届いた出来事でボタンが上がっているのを見て終える。
  const watch = (e) => { if (e.buttons === 0) end(); };
  el.knob.addEventListener('pointermove', move);
  el.knob.addEventListener('pointerup', end);
  el.knob.addEventListener('pointercancel', end);
  el.knob.addEventListener('lostpointercapture', end);
  document.addEventListener('pointermove', watch, true);
});
el.knob.addEventListener('wheel', (event) => {
  event.preventDefault();
  setVolume(state.volume + (event.deltaY < 0 ? 2 : -2));
}, { passive: false });
el.knob.addEventListener('keydown', (event) => {
  const step = { ArrowUp: 2, ArrowRight: 2, ArrowDown: -2, ArrowLeft: -2, PageUp: 10, PageDown: -10 }[event.key];
  if (step) { event.preventDefault(); setVolume(state.volume + step); }
  else if (event.key === 'Home') { event.preventDefault(); setVolume(0); }
  else if (event.key === 'End') { event.preventDefault(); setVolume(100); }
});

// プレイヤーの中の音量のつまみで変えられたら、こちらのツマミも合わせる。
setInterval(() => {
  if (!playerReady || draggingKnob || Date.now() - volumeSetAt < 2000) return;
  const volume = player.getVolume();
  if (Number.isFinite(volume) && Math.round(volume) !== state.volume) {
    state.volume = Math.round(volume);
    renderVolume();
    saveState();
  }
}, 1000);

// 題の帯のボタン。隠す前に、再生を止める。
document.getElementById('win-min').addEventListener('click', () => {
  onWindowVisible(false);
  appWindow.minimize();
});
document.getElementById('win-close').addEventListener('click', () => {
  onWindowVisible(false);
  appWindow.hide();
});

document.getElementById('link-terms').addEventListener('click', (event) => {
  event.preventDefault();
  invoke('open_link', { which: 'terms' });
});
document.getElementById('link-privacy').addEventListener('click', (event) => {
  event.preventDefault();
  invoke('open_link', { which: 'privacy' });
});

// YouTube のアカウントの窓（ログイン・ログアウト）を出す。出すのは、YouTube と Google 自身のページ。
document.getElementById('link-account').addEventListener('click', (event) => {
  event.preventDefault();
  invoke('open_account').catch((error) => debug(`account window failed: ${error}`));
});

// 右クリックのメニュー（WebView の既定の物）は出さない。入力の欄だけは、貼り付けのために出す。
document.addEventListener('contextmenu', (event) => { if (!event.target.closest('input')) event.preventDefault(); });

listen('window-visible', (event) => onWindowVisible(Boolean(event.payload)));
listen('select-genre', (event) => selectGenre(Number(event.payload)));
// アカウントの窓が閉じた。ログインの状態が変わったかもしれないときは、プレイヤーを作り直す
// （作り直すまで、プレイヤーは前の状態のまま）。曲は、選んであるジャンルの最初からになる。
listen('account-closed', (event) => {
  debug(`account window closed changed=${event.payload}`);
  if (event.payload && state.genres.length) selectGenre(state.current);
});

renderPresets();
renderToggles();
renderVolume();
syncTray();
loadYouTubeApi();
