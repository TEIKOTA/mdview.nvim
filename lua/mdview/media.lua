--- 画像・GIF・動画の「取得 → PNG 化 → 端末へ送る → 置く」を取りまとめる。
---
--- render.lua からは resolve(src) で状態だけを聞かれる（取得は裏で始まり、
--- 終わったら on_change で組み直しを頼む）。置く処理は Placer が窓ごとに持つ。

local image = require "mdview.image"

local M = {}

---@class mdview.MediaEntry
---@field state "loading"|"ready"|"error"
---@field path? string 表示に使う PNG（静止画）
---@field frames? string[] コマの PNG（GIF・動画）
---@field ids? integer[] コマごとの端末の画像 id
---@field id? integer 静止画の端末の画像 id
---@field w? integer
---@field h? integer
---@field mtime? integer 手元のファイルの更新時刻（変わったら取り直す）
---@field key string

---@type table<string, mdview.MediaEntry>
local entries = {}
local by_key = {}
local seq = 0

local function opts()
  return require("mdview.config").options.image
end

--- 画像を出す設定・端末か
function M.enabled()
  local e = opts().enabled
  if e == "auto" then return image.supports_kitty() end
  return e == true
end

local function finish(entry, on_change)
  if on_change then on_change() end
  return entry
end

local function load_still(entry, file, on_change)
  image.ensure_png_async(file, function(png)
    if not png then
      entry.state = "error"
    else
      entry.path = png
      entry.w, entry.h = image.image_dimensions(png)
      entry.id = image.new_id()
      entry.state = entry.w and "ready" or "error"
    end
    finish(entry, on_change)
  end)
end

local function load_anim(entry, file, on_change)
  local o = opts()
  image.extract_frames_async(file, o.fps, o.max_frames, function(frames)
    if not frames then
      entry.state = "error"
    else
      entry.frames = frames
      entry.w, entry.h = image.image_dimensions(frames[1])
      entry.ids = {}
      for i = 1, #frames do
        entry.ids[i] = image.new_id()
      end
      entry.frame = 1
      entry.state = entry.w and "ready" or "error"
    end
    finish(entry, on_change)
  end)
end

local function load_file(entry, file, on_change)
  if image.is_video_content(file) or image.is_video_file(file) or image.is_animated_gif(file) then
    load_anim(entry, file, on_change)
  else
    load_still(entry, file, on_change)
  end
end

local function new_entry(id_key)
  seq = seq + 1
  local entry = { state = "loading", key = id_key .. "#" .. seq }
  entries[id_key] = entry
  by_key[entry.key] = entry
  return entry
end

--- 画像の書き方（src）から、いまの状態を返す。まだなら取得を始める。
---@param src string
---@param base_dir? string 相対パスの起点（md のあるディレクトリ）
---@param on_change? fun() 状態が変わった時に呼ぶ（組み直しの依頼）
---@return mdview.MediaEntry?
function M.resolve(src, base_dir, on_change)
  if not M.enabled() then return nil end
  if image.is_url(src) then
    if image.is_badge_url(src) then return nil end
    local entry = entries[src]
    if entry then return entry end
    entry = new_entry(src)
    image.download_async(src, function(path)
      if not path then
        entry.state = "error"
        finish(entry, on_change)
      else
        load_file(entry, path, on_change)
      end
    end)
    return entry
  end

  local file = src:gsub("[?#].*$", "")
  if file:sub(1, 1) == "~" then
    file = vim.fn.expand(file)
  elseif file:sub(1, 1) ~= "/" and base_dir then
    file = base_dir .. "/" .. file
  end
  file = vim.fs.normalize(file)
  local mtime = vim.fn.getftime(file)
  local entry = entries[file]
  if entry and entry.mtime == mtime then return entry end
  entry = new_entry(file)
  entry.mtime = mtime
  if mtime < 0 then
    entry.state = "error"
    return entry
  end
  load_file(entry, file, on_change)
  return entry
end

--- 外で作った entry（見出しの画像など）を、置く係から引けるように登録する
function M.register(entry)
  by_key[entry.key] = entry
end

function M.get(key)
  return by_key[key]
end

--- テスト用: 覚えた状態を全部捨てる
function M._reset()
  entries, by_key = {}, {}
end

-- ============================================================================
-- 置く（窓ごと）
-- ============================================================================

-- ============================================================================
-- 浮き窓・補完の一覧との重なり
--
-- Kitty の画像は文字より手前に描かれるので、nvim の浮き窓（telescope・補完・which-key 等）を
-- 画像の上に開いても画像は隠れない。重なる画像は置き場所を消し（データは端末に残す）、
-- 重ならなくなったら a=p で置き直す。一部だけ重なる画像も丸ごと隠す。
-- ============================================================================

--- いまのタブの浮き窓と補完の一覧（pum）の画面上の矩形（1 始まり、枠を含む）。
--- 隠している浮き窓（hide）は除く。mdview 自身の picker のプレビュー欄も除かない（除くと、
--- 枠の無い配置や :Telescope resume で元の重なりが戻りうるため）。
---@return { row: integer, col: integer, rows: integer, cols: integer }[]
function M.occluders()
  local out = {}
  for _, w in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
    local ok, c = pcall(vim.api.nvim_win_get_config, w)
    if ok and c.relative and c.relative ~= "" and not c.hide then
      local info = vim.fn.getwininfo(w)[1]
      if info then
        local t, r, b, l = image.border_sizes(w)
        out[#out + 1] = { row = info.winrow, col = info.wincol, rows = info.height + t + b, cols = info.width + l + r }
      end
    end
  end
  local pum = vim.fn.pum_getpos()
  if pum and pum.height then
    out[#out + 1] = {
      row = pum.row + 1,
      col = pum.col + 1,
      rows = pum.height,
      cols = pum.width + ((pum.scrollbar and pum.scrollbar ~= 0) and 1 or 0),
    }
  end
  return out
end

local function signature(occ)
  local t = {}
  for i, o in ipairs(occ) do
    t[i] = o.row .. "," .. o.col .. "," .. o.rows .. "," .. o.cols
  end
  return table.concat(t, ";")
end

--- 2 つの矩形が 1 マスでも重なるか
function M.overlaps(a, b)
  return a.row < b.row + b.rows and b.row < a.row + a.rows and a.col < b.col + b.cols and b.col < a.col + a.cols
end

local function occluded(r, occ)
  for _, o in ipairs(occ) do
    if M.overlaps(r, o) then return true end
  end
  return false
end

-- ============================================================================
-- 全部を止める（picker を開いている間など）
--
-- 真偽の旗だと、止めた後に error が起きると戻す機会を失って永遠に隠れたままになる。
-- 代わりに「止める条件」を関数で持ち、置くたびに聞く（picker なら「prompt の buffer が有効な間」）。
-- 条件が崩れれば、次に置く時に自然に戻る。
-- ============================================================================

local suspender = nil

--- 止める条件を決める（nil で止めない）。決めたらすぐ置き直す
---@param fn? fun(): boolean
function M.set_suspender(fn)
  suspender = fn
  M.refresh()
end

function M.is_suspended()
  if not suspender then return false end
  local ok, v = pcall(suspender)
  if ok and v then return true end
  suspender = nil -- 条件が崩れた（または error）。以後は止めない
  return false
end

local placers = setmetatable({}, { __mode = "k" })
local placer_seq = 0

--- 全部の置く係を、いまの浮き窓に合わせて置き直す。
--- 位置の変わらない画像には何も送らない（重なりが変わった物だけ消す・戻す）
function M.refresh()
  for p in pairs(placers) do
    if p.win and p.images then p:place(p.win, p.images, { only_changed = true }) end
  end
end

--- 重なった画像を、いますぐ隠す（戻すのは debounce の後の refresh に任せる）
function M.hide_overlapping()
  local occ = M.occluders()
  if #occ == 0 then return end
  for p in pairs(placers) do
    p:hide_where(occ)
  end
end

-- 浮き窓が開く・閉じる・動く・補完の一覧が出る、のたびに: 隠すのは次の tick ですぐ、
-- 戻すのは REFRESH_MS まとめてから（隠れるまでのちらつきを減らし、戻す時の連打を防ぐ）。
M.REFRESH_MS = 30
-- 浮き窓の「位置だけの変更」と hide の切り替えではイベントが出ないので、
-- 浮き窓か補完の一覧があって画像を置いている間だけ、この間隔で矩形の変化を確かめる
M.POLL_MS = 100
local refresh_timer, poll_timer, watching = nil, nil, false
local last_sig = ""

local function has_images()
  for p in pairs(placers) do
    if p.win and p.images and #p.images > 0 then return true end
  end
  return false
end

local function update_poll()
  local occ = M.occluders()
  last_sig = signature(occ)
  if #occ > 0 and has_images() then
    if not poll_timer:is_active() then
      poll_timer:start(
        M.POLL_MS,
        M.POLL_MS,
        vim.schedule_wrap(function()
          M.poll()
        end)
      )
    end
  else
    poll_timer:stop()
  end
end

--- 浮き窓の矩形が前回から変わっていたら隠す・置き直す（POLL_MS ごと）
function M.poll()
  local occ = M.occluders()
  local sig = signature(occ)
  if sig ~= last_sig then
    M.hide_overlapping()
    M.refresh()
  end
  update_poll()
end

local function on_event()
  vim.schedule(M.hide_overlapping)
  refresh_timer:stop()
  refresh_timer:start(
    M.REFRESH_MS,
    0,
    vim.schedule_wrap(function()
      M.refresh()
      update_poll()
    end)
  )
end

local function watch()
  if watching then return end
  watching = true
  refresh_timer = vim.uv.new_timer()
  poll_timer = vim.uv.new_timer()
  vim.api.nvim_create_autocmd(
    { "WinNew", "WinClosed", "WinResized", "WinScrolled", "CompleteChanged", "CompleteDone", "TabEnter", "BufWipeout" },
    {
      group = vim.api.nvim_create_augroup("mdview_occlusion", { clear = true }),
      callback = on_event,
    }
  )
end

---@class mdview.Placer
local Placer = {}
Placer.__index = Placer

function M.new_placer()
  placer_seq = placer_seq + 1
  -- placement id は (画像 id, p) の組で決まるので、置く係ごとに番号の帯を分ける（同じ画像を 2 つのプレビューに出しても衝突しない）
  local p = setmetatable({ placed = {}, timer = nil, pid_base = placer_seq * 10000 }, Placer)
  placers[p] = true
  watch()
  return p
end

--- 文書の画像を窓に置く。見えなくなった・重なった置き場所は先に消してから置く（a=d が a=p より前）。
---@param win integer
---@param images table render.layout の doc.images
---@param popts? { only_changed?: boolean } only_changed は「前と同じ場所に置いている画像は送り直さない」
function Placer:place(win, images, popts)
  if not M.enabled() then return end
  -- 別のタブにある窓の画像を、いまのタブの上に描かない
  if not vim.api.nvim_win_is_valid(win) or vim.api.nvim_win_get_tabpage(win) ~= vim.api.nvim_get_current_tabpage() then
    self:clear()
    return
  end
  -- 窓が自分の buffer を出していなければ置かない（:enew した窓・md に戻った窓の上に古い画像を置かない）
  local want_buf = self.buf_of and self.buf_of()
  if want_buf and vim.api.nvim_win_get_buf(win) ~= want_buf then
    self:clear()
    return
  end
  self.win, self.images = win, images
  if M.is_suspended() then
    self:clear()
    return
  end
  local retransmit = opts().ghostty_retransmit and image.is_ghostty()
  local occ = M.occluders()
  local only_changed = popts and popts.only_changed
  local rects, robjs, now, puts = {}, {}, {}, {}
  local has_anim = false
  for idx, im in ipairs(images) do
    local e = im.key and by_key[im.key]
    if e and e.state == "ready" then
      local id, path
      if e.frames then
        id, path = e.ids[e.frame], e.frames[e.frame]
      else
        id, path = e.id, e.path
      end
      local r = image.rect(win, im.row, im.col, im.cols, im.rows, e.w, e.h)
      -- 見えない画像・浮き窓に重なる画像は送りも置きもしない（置いていたら消す）
      if r and not occluded(r, occ) then
        local pid = self.pid_base + idx
        local k = id .. ":" .. pid
        local rs = table.concat({ r.row, r.col, r.rows, r.cols, r.crop }, ",")
        if not (only_changed and self.placed[k] and self.rects and self.rects[k] == rs) then
          puts[#puts + 1] = { id, path, pid, r }
        end
        now[k] = { id, pid }
        rects[k], robjs[k] = rs, r
        if e.frames and #e.frames > 1 then has_anim = true end
      end
    end
  end
  image.begin_batch()
  for k, v in pairs(self.placed) do
    if not now[k] then image.unplace(v[1], v[2]) end
  end
  for _, x in ipairs(puts) do
    image.transmit(x[1], x[2])
    image.put_rect(x[1], x[3], x[4], { retransmit = retransmit })
  end
  image.flush_batch()
  self.placed = now
  self.rects, self.robjs = rects, robjs
  if has_anim then
    self:start_anim()
  else
    self:stop_anim()
  end
  update_poll()
end

--- 置いている画像のうち、occ のどれかに重なる物だけをいますぐ消す（置き直しはしない）
function Placer:hide_where(occ)
  if not self.robjs then return end
  local hidden = {}
  for k, r in pairs(self.robjs) do
    if self.placed[k] and occluded(r, occ) then hidden[#hidden + 1] = k end
  end
  if #hidden == 0 then return end
  image.begin_batch()
  for _, k in ipairs(hidden) do
    local v = self.placed[k]
    image.unplace(v[1], v[2])
    self.placed[k], self.robjs[k], self.rects[k] = nil, nil, nil
  end
  image.flush_batch()
end

--- 置いたものを消し、置く場所も忘れる（プレビューをやめた時。refresh で置き直さない）
function Placer:forget()
  self:clear()
  self.win, self.images = nil, nil
end

--- 置いたものを全部消す（場所は覚えておく。隠すだけの時）
function Placer:clear()
  self:stop_anim()
  if next(self.placed) == nil then return end
  image.begin_batch()
  for _, v in pairs(self.placed) do
    image.unplace(v[1], v[2])
  end
  image.flush_batch()
  self.placed = {}
  self.rects, self.robjs = {}, {}
end

--- 見えている GIF・動画のコマを 1 つ進める
function Placer:tick()
  if not (self.win and vim.api.nvim_win_is_valid(self.win)) then
    self:stop_anim()
    return
  end
  local seen = {}
  for _, im in ipairs(self.images or {}) do
    local e = im.key and by_key[im.key]
    if e and e.frames and not seen[e] then
      seen[e] = true
      e.frame = e.frame % #e.frames + 1
    end
  end
  self:place(self.win, self.images)
end

function Placer:start_anim()
  if self.timer then return end
  local interval = math.floor(1000 / math.max(1, opts().fps))
  self.timer = vim.uv.new_timer()
  self.timer:start(
    interval,
    interval,
    vim.schedule_wrap(function()
      if self.timer then self:tick() end
    end)
  )
end

function Placer:stop_anim()
  if self.timer then
    self.timer:stop()
    self.timer:close()
    self.timer = nil
  end
end

return M
