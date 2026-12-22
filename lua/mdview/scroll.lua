--- mb で開いたブラウザのページを、nvim のスクロールに合わせて動かす。
---
--- nvim の窓の一番上の行を、ページの一番上に出す（カーソルを動かすだけで窓がスクロールしなければ、ページも動かない）。
--- ページの要素に付いた元の行番号（data-sourcepos。Qiita CLI の表示が付ける）で場所を引き、要素の中・間は行数の比で割り振る。
--- 行は小数で送る（smoothscroll で、折り返した長い行の途中から窓が始まる時）。
--- data-sourcepos が無いページでは、全体の行数の比でスクロールする。
---
--- なめらかに見せるための 3 つ:
--- - 送る間隔: 待ってまとめる（debounce）と、キーの押しっぱなし（30〜50ms 間隔）の間は送られず、離した時に一気に飛ぶ。
---   そこで最初の動きはすぐ送り、続く動きは interval_ms ごとに最後の位置を送る（throttle）
--- - ページの側: 目標の位置へ毎フレーム近づける（指数的に追う。smooth_ms でほぼ追いつく）。
---   新しい目標が来ても行き先を差し替えるだけで、動きは途切れない
--- - cmux を 1 回呼ぶのは約 17ms（nvim は待たない）。走っている間に来た動きは、終わってから最後の 1 回だけ送る
---
--- ページを動かすのは cmux のタブに JS を流す（tabs.eval）ので、cmux の中で、mb で開いたタブがある時だけ動く。

local M = {}

local api = vim.api
local uv = vim.uv or vim.loop

M.deps = {
  tabs = function()
    return require "mdview.tabs"
  end,
  enabled = function()
    return require("mdview.config").options.browser.scroll_sync ~= false
  end,
  --- ページがほぼ追いつくまでの時間（ms）。0 なら瞬時に移る
  smooth_ms = function()
    return require("mdview.config").options.browser.scroll_smooth_ms or 100
  end,
  --- 動き続けている間に送る間隔
  interval_ms = 30,
  --- 保存の後、ページが組み直されてから合わせ直すまでの時間
  after_write_ms = 800,
  --- mb で開いた後、ページが読み込まれてから合わせるまでの時間
  after_open_ms = 1500,
}

--- ページで走らせる JS。L は本文の行番号（frontmatter を除いた 1 始まりの小数）、R は窓の中の高さ（0〜1）、
--- N は本文の行数、S はほぼ追いつくまでの時間（ms）。
--- 合わせた後に画像が遅れて読み込まれると、下の要素が押し下げられてずれる。合わせてから FOLLOW_MS の間は
--- ページの高さの変化を見張り、変わったら同じ行に合わせ直す（その間にページを手で動かしても、高さが変われば戻る）
local JS = [[
(() => {
  const FOLLOW_MS = 3000;
  const goal = ({ L, R, N }) => {
    const Li = Math.floor(L);
    const es = document.querySelectorAll("[data-sourcepos]");
    const root = document.scrollingElement || document.documentElement;
    // c: L を含む要素（始まりが遅い方、同じなら後＝深い方）。p: L より前に終わる要素（終わりが遅い方）。n: L より後に始まる最初の要素
    let c = null, p = null, n = null;
    for (const e of es) {
      const m = /^(\d+):\d+-(\d+):/.exec(e.getAttribute("data-sourcepos"));
      if (!m) continue;
      const s = +m[1], t = +m[2];
      if (s <= Li && Li <= t) { if (!c || s >= c.s) c = { e, s, t }; }
      else if (t < Li) { if (!p || t >= p.t) p = { e, s, t }; }
      else if (!n || s < n.s) n = { e, s };
    }
    const top = (e) => e.getBoundingClientRect().top + scrollY;
    let y;
    if (!es.length) {
      y = (root.scrollHeight - innerHeight) * (L - 1) / Math.max(1, N - 1) + R * innerHeight;
    } else if (c) {
      y = top(c.e) + c.e.getBoundingClientRect().height * (L - c.s) / (c.t - c.s + 1);
    } else if (!p) {
      y = n ? top(n.e) : 0;
    } else {
      const y1 = top(p.e) + p.e.getBoundingClientRect().height;
      const y2 = n ? top(n.e) : root.scrollHeight;
      const s2 = n ? n.s : N + 1;
      y = y1 + (y2 - y1) * (L - p.t) / Math.max(1, s2 - p.t);
    }
    const max = Math.max(0, root.scrollHeight - innerHeight);
    return Math.min(max, Math.max(0, y - R * innerHeight));
  };
  // 目標へ毎フレーム近づける。時定数は S の 1/3（S で 95%% 追いつく）
  const sm = window.__mdviewSmooth || (window.__mdviewSmooth = { y: scrollY, goal: scrollY, raf: 0, last: 0, tau: 1 });
  const move = (g, S) => {
    sm.goal = g;
    sm.tau = S / 3;
    if (S <= 0 || typeof requestAnimationFrame === "undefined") {
      if (sm.raf && typeof cancelAnimationFrame !== "undefined") cancelAnimationFrame(sm.raf);
      sm.raf = 0; sm.y = g;
      scrollTo(0, g);
      return;
    }
    if (sm.raf) return;
    sm.y = scrollY;
    sm.last = performance.now();
    const step = (now) => {
      const dt = Math.max(0, now - sm.last);
      sm.last = now;
      sm.y += (sm.goal - sm.y) * (1 - Math.exp(-dt / sm.tau));
      if (Math.abs(sm.goal - sm.y) < 0.5) { sm.y = sm.goal; sm.raf = 0; }
      else sm.raf = requestAnimationFrame(step);
      scrollTo(0, sm.y);
    };
    sm.raf = requestAnimationFrame(step);
  };
  const target = { L: %.3f, R: %.4f, N: %d, S: %d, at: Date.now() };
  window.__mdviewScroll = { target, goal, move };
  if (!window.__mdviewScrollRO && typeof ResizeObserver !== "undefined" && document.body) {
    window.__mdviewScrollRO = new ResizeObserver(() => {
      const w = window.__mdviewScroll;
      if (w && Date.now() - w.target.at < FOLLOW_MS) w.move(w.goal(w.target), w.target.S);
    });
    window.__mdviewScrollRO.observe(document.body);
  }
  const g = goal(target);
  move(g, target.S);
  return g;
})()
]]

function M.script(line, ratio, total, smooth)
  return JS:format(line, ratio, total, smooth or 0)
end

--- frontmatter（先頭の --- から次の --- まで）の行数。Qiita CLI は frontmatter を除いた本文で行を数える
function M.frontmatter_lines(lines)
  if lines[1] ~= "---" then return 0 end
  for i = 2, #lines do
    if lines[i] == "---" then return i end
  end
  return 0
end

--- 窓の一番上の行が、折り返した段のうち何段ぶん上へ隠れているか（0 以上 1 未満。smoothscroll の時だけ 0 でない）
local function skipped_frac(win, lnum, skipcol)
  if skipcol <= 0 or not api.nvim_win_text_height or not vim.wo[win].wrap then return 0 end
  local ok1, all = pcall(api.nvim_win_text_height, win, { start_row = lnum - 1, end_row = lnum - 1 })
  local ok2, hidden = pcall(api.nvim_win_text_height, win, { start_row = lnum - 1, end_row = lnum - 1, end_vcol = skipcol })
  if not (ok1 and ok2) or all.all <= 1 then return 0 end
  return math.min(all.all - 1, hidden.all) / all.all
end

--- win の今の位置: { key, line（本文の行。小数）, ratio, total }。合わせる相手でなければ nil。
--- 窓の一番上の行を、ページの一番上に合わせる（ratio は 0）。カーソルの行に合わせると、nvim の 1 段とページの 1 行の
--- 長さが違うので、カーソルが窓の中を下りるだけでページが行ったり来たりした（2026-11-28、本物のタブで測って逆向きの動きが出た）
function M.position(win)
  local buf = api.nvim_win_get_buf(win)
  local view = api.nvim_win_call(win, vim.fn.winsaveview)
  local src, lnum = buf, view.topline
  local ok, s = pcall(api.nvim_buf_get_var, buf, "mdview_source")
  if ok and package.loaded["mdview.view"] then
    -- プレビューの窓なら、表示の行から元の md の行へ戻す
    local st = require("mdview.view").get(buf)
    if not (st and st.doc) then return nil end
    src, lnum = s, require("mdview.render").line_for_row(st.doc, lnum - 1, true)
  else
    lnum = lnum + skipped_frac(win, lnum, view.skipcol or 0)
  end
  local key = vim.fs.normalize(api.nvim_buf_get_name(src))
  if key == "" or not key:match "%.md$" then return nil end
  local tabs = M.deps.tabs()
  if not tabs.has(key) then return nil end
  local lines = api.nvim_buf_get_lines(src, 0, -1, false)
  local skip = M.frontmatter_lines(lines)
  return {
    key = key,
    line = math.max(1, lnum - skip),
    ratio = 0,
    total = math.max(1, #lines - skip),
  }
end

local busy = false
local queued -- 走っている間に来た、最後の位置 { pos, force }
local last -- 最後に送った位置（同じなら送らない）

local function same(a, b)
  return a and b and a.key == b.key and math.abs(a.line - b.line) < 0.001 and math.abs(a.ratio - b.ratio) < 0.001
end

local function send(pos, force)
  if busy then
    -- 保存の後の送り直し（force）は、後から来た動きに上書きされても落とさない
    queued = { pos = pos, force = force or (queued and queued.force) }
    return
  end
  if not force and same(pos, last) then return end
  busy, last = true, pos
  M.deps.tabs().eval(pos.key, M.script(pos.line, pos.ratio, pos.total, M.deps.smooth_ms()), function()
    busy = false
    local q = queued
    queued = nil
    if q then send(q.pos, q.force) end
  end)
end

--- 今の窓の位置を送る
local function fire(force)
  if not M.deps.enabled() then return end
  local ok, pos = pcall(M.position, api.nvim_get_current_win())
  if ok and pos then send(pos, force) end
end

local tick -- 動き続けている間の間隔の timer
local dirty = false -- 間隔の間に動いたか
local delayed -- 保存・開いた後の 1 回の timer

--- 動いた時に呼ぶ。最初はすぐ送り、続く動きは interval_ms ごとにまとめて送る。
--- delay を渡すと、その後に 1 回だけ送る（force なら同じ位置でも送り直す）
function M.schedule(delay, force)
  if not M.deps.enabled() then return end
  if delay then
    delayed = delayed or uv.new_timer()
    delayed:stop()
    delayed:start(delay, 0, vim.schedule_wrap(function()
      fire(force)
    end))
    return
  end
  if tick and tick:is_active() then
    dirty = true
    return
  end
  fire()
  tick = tick or uv.new_timer()
  tick:start(M.deps.interval_ms, M.deps.interval_ms, vim.schedule_wrap(function()
    if dirty then
      dirty = false
      fire()
    else
      tick:stop()
    end
  end))
end

local enabled = false

--- 追従を始める（mb でタブを開いた時に呼ぶ。何度呼んでもよい）
function M.enable()
  if enabled then return end
  enabled = true
  local group = api.nvim_create_augroup("mdview_scroll", { clear = true })
  api.nvim_create_autocmd({ "CursorMoved", "CursorMovedI", "WinScrolled", "BufEnter" }, {
    group = group,
    callback = function()
      M.schedule()
    end,
  })
  api.nvim_create_autocmd("BufWritePost", {
    group = group,
    pattern = "*.md",
    callback = function()
      M.schedule(M.deps.after_write_ms, true)
    end,
  })
end

--- テスト用
function M._reset()
  if tick then tick:stop() end
  if delayed then delayed:stop() end
  busy, queued, last, enabled, dirty = false, nil, nil, false, false
  pcall(api.nvim_del_augroup_by_name, "mdview_scroll")
end

return M
