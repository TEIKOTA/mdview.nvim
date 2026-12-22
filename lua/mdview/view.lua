--- 表示の切り替えとプレビューの窓・buffer の世話。
---
---   "source"  … md だけ（プレビューを出さない）
---   "split"   … 横並び（右にプレビュー。カーソルの段落へ自動でスクロール）
---   "preview" … プレビューだけ（md の窓にプレビューを出す）
---
--- キーは 2 つで、規則は 1 つ: 押したキーの表示に今いれば md だけに戻り、いなければその表示へ移る。
---   <leader>mp（M.preview）… md だけ ⇔ プレビューだけ（よく切り替える組）
---   <leader>ms（M.split）  … md だけ ⇔ 横並び

local config = require "mdview.config"
local render = require "mdview.render"
local media = require "mdview.media"
local live = require "mdview.live"
local heading = require "mdview.heading"

local M = {}

local api = vim.api
local ns = api.nvim_create_namespace "mdview"
M.ns = ns


---@class mdview.State
---@field src integer 元の md の buffer
---@field prev integer プレビューの buffer
---@field state "source"|"split"|"preview"
---@field src_win? integer md の窓
---@field prev_win? integer プレビューの窓
---@field doc? table
---@field tick? integer 最後に組んだ時の changedtick
---@field width? integer
---@field stats number[] 更新 1 回の時間（ms、新しい順に最大 50）

---@type table<integer, mdview.State>
local states = {}

local function source_of(buf)
  local ok, src = pcall(api.nvim_buf_get_var, buf, "mdview_source")
  if ok and states[src] then return src end
  return buf
end

function M.get(buf)
  return states[source_of(buf or api.nvim_get_current_buf())]
end

local function soft_break_for(st)
  local sb = config.options.soft_break
  if sb ~= "auto" then return sb end
  local name = api.nvim_buf_get_name(st.src)
  return name:find("/qiita/public/", 1, true) and "newline" or "join"
end

local function text_width(win)
  local info = vim.fn.getwininfo(win)[1]
  local w = info.width - (info.textoff or 0) - 1
  local max = config.options.max_width
  if max and w > max then w = max end
  return math.max(w, 10)
end

-- ============================================================================
-- 組む・書く
-- ============================================================================

--- doc をプレビューの buffer に書く（行と extmark）
---@param buf integer
---@param doc table
function M.apply(buf, doc)
  vim.bo[buf].modifiable = true
  api.nvim_buf_set_lines(buf, 0, -1, false, doc.lines)
  vim.bo[buf].modifiable = false
  vim.bo[buf].modified = false
  api.nvim_buf_clear_namespace(buf, ns, 0, -1)
  local set = api.nvim_buf_set_extmark
  for _, h in ipairs(doc.line_hls) do
    set(buf, ns, h[1], 0, { line_hl_group = h[2], priority = 50 })
  end
  for _, m in ipairs(doc.marks) do
    set(buf, ns, m[1], m[2], { end_col = m[3], hl_group = m[4], priority = 110 })
  end
end

local function prev_win(st)
  if st.state == "split" then return st.prev_win end
  if st.state == "preview" then return st.src_win end
end

local function schedule_place(st)
  if st.place_pending then return end
  st.place_pending = true
  vim.schedule(function()
    st.place_pending = false
    local win = prev_win(st)
    if not (win and api.nvim_win_is_valid(win) and st.doc) then return end
    if #st.doc.images == 0 and next(st.placer.placed) == nil then return end
    -- 画面への書き出しを先に済ませてから置く（置いた後に nvim が描き直して位置がずれないように）
    vim.cmd.redraw()
    st.placer:place(win, st.doc.images)
  end)
end

--- プレビューを組み直す。
---@param st mdview.State
---@param force? boolean 中身が同じでも組み直す（幅・画像の状態が変わった時）
function M.update(st, force)
  local win = prev_win(st)
  if not (win and api.nvim_win_is_valid(win)) then return end
  local tick = api.nvim_buf_get_changedtick(st.src)
  local width = text_width(win)
  if not force and st.tick == tick and st.width == width then return end
  local t0 = vim.uv.hrtime()
  local lines = api.nvim_buf_get_lines(st.src, 0, -1, false)
  local base_dir = vim.fs.dirname(api.nvim_buf_get_name(st.src))
  local o = config.options
  local use_heading = heading.enabled()
  render.new_generation()
  local doc = render.layout(lines, {
    width = width,
    soft_break = soft_break_for(st),
    budoux = o.budoux,
    max_rows = o.image.max_rows,
    cell = media.enabled() and require("mdview.image").get_cell_size(o.image.cell_size) or nil,
    heading = use_heading and heading.request or nil,
    heading_scale = use_heading and heading.scale or nil,
    heading_generation = heading.generation(),
    resolve = function(src)
      return media.resolve(src, base_dir, function()
        if states[st.src] == st then M.update(st, true) end
      end)
    end,
  })
  M.apply(st.prev, doc)
  st.doc, st.tick, st.width = doc, tick, width
  table.insert(st.stats, 1, (vim.uv.hrtime() - t0) / 1e6)
  st.stats[51] = nil
  if st.state == "split" then M.sync(st) end
  schedule_place(st)
end

-- ============================================================================
-- スクロールの追従
-- ============================================================================

--- 横並びの時、md のカーソルのある段落をプレビューの同じ高さに出す
function M.sync(st)
  if st.state ~= "split" or not st.doc then return end
  local sw, pw = st.src_win, st.prev_win
  if not (sw and pw and api.nvim_win_is_valid(sw) and api.nvim_win_is_valid(pw)) then return end
  if api.nvim_win_get_buf(sw) ~= st.src then return end
  local lnum = api.nvim_win_get_cursor(sw)[1]
  local row = render.row_for_line(st.doc, lnum)
  local winline = api.nvim_win_call(sw, vim.fn.winline)
  local nlines = math.max(1, #st.doc.lines)
  local target = math.min(row + 1, nlines)
  local topline = math.max(1, target - (winline - 1))
  local cur = vim.fn.getwininfo(pw)[1].topline
  api.nvim_win_call(pw, function()
    vim.fn.winrestview { topline = topline, lnum = target, col = 0 }
  end)
  if cur ~= topline then schedule_place(st) end
end

-- ============================================================================
-- 窓と buffer
-- ============================================================================

local function setup_prev_win(win)
  local wo = vim.wo[win]
  wo.wrap = false
  wo.number = false
  wo.relativenumber = false
  wo.signcolumn = "no"
  wo.foldcolumn = "0"
  wo.statuscolumn = ""
  wo.list = false
  wo.spell = false
  wo.cursorline = false
  wo.conceallevel = 0
  wo.foldenable = false
end

local function ensure_prev_buf(st)
  if st.prev and api.nvim_buf_is_valid(st.prev) then return st.prev end
  local buf = api.nvim_create_buf(false, true)
  vim.bo[buf].bufhidden = "hide"
  vim.bo[buf].filetype = "mdview"
  vim.bo[buf].modifiable = false
  pcall(api.nvim_buf_set_name, buf, "mdview://" .. vim.fn.fnamemodify(api.nvim_buf_get_name(st.src), ":t") .. "#" .. st.src)
  api.nvim_buf_set_var(buf, "mdview_source", st.src)
  -- プレビューの buffer の中でも同じキーで切り替えられるように
  local keys = config.options.keys or {}
  for kind, plug in pairs { preview = "<Plug>(mdview-toggle)", split = "<Plug>(mdview-split)" } do
    local fn = function()
      M.show(kind, st.src)
    end
    vim.keymap.set("n", plug, fn, { buffer = buf })
    if keys[kind] then vim.keymap.set("n", keys[kind], fn, { buffer = buf, desc = "mdview: " .. kind }) end
  end
  st.prev = buf
  return buf
end

local function get_state(src)
  local st = states[src]
  if not st then
    st = { src = src, state = "source", stats = {}, placer = media.new_placer() }
    -- 置く係は、窓がプレビューの buffer を出している時だけ置く（別の buffer を開いた窓には置かない）
    st.placer.buf_of = function()
      return st.prev
    end
    states[src] = st
  end
  return st
end

local function attach_live(st)
  if st.live then return end
  local o = config.options.update
  st.live = live.attach(st.src, function()
    M.update(st)
  end, {
    debounce_ms = o.debounce_ms,
    idle_ms = o.idle_ms,
    on_cursor = function()
      M.sync(st)
    end,
  })
  st.group = api.nvim_create_augroup("mdview_view_" .. st.src, { clear = true })
  api.nvim_create_autocmd("WinScrolled", {
    group = st.group,
    callback = function()
      local w = prev_win(st)
      if w and vim.v.event[tostring(w)] then schedule_place(st) end
    end,
  })
  api.nvim_create_autocmd({ "WinResized", "VimResized" }, {
    group = st.group,
    callback = function()
      M.update(st)
      schedule_place(st)
    end,
  })
  api.nvim_create_autocmd("WinClosed", {
    group = st.group,
    callback = function(ev)
      local closed = tonumber(ev.match)
      if st.state == "split" and closed == st.prev_win then
        vim.schedule(function()
          M.set_state(st, "source")
        end)
      elseif st.state == "split" and closed == st.src_win then
        -- md の窓を閉じたら、残ったプレビューも一緒に閉じる
        vim.schedule(function()
          M.set_state(st, "source")
        end)
      end
    end,
  })
  api.nvim_create_autocmd({ "TabLeave", "BufWinLeave" }, {
    group = st.group,
    callback = function(ev)
      if ev.event == "TabLeave" or ev.buf == st.prev then st.placer:clear() end
      if ev.event == "BufWinLeave" and ev.buf == st.prev and st.state == "preview" then
        vim.schedule(function()
          if st.state == "preview" and not (st.src_win and api.nvim_win_is_valid(st.src_win) and api.nvim_win_get_buf(st.src_win) == st.prev) then
            st.state = "source"
            M.detach(st)
          end
        end)
      end
    end,
  })
  api.nvim_create_autocmd("TabEnter", {
    group = st.group,
    callback = function()
      schedule_place(st)
    end,
  })
  api.nvim_create_autocmd("BufWipeout", {
    group = st.group,
    buffer = st.src,
    callback = function()
      M.set_state(st, "source")
      states[st.src] = nil
    end,
  })
end

function M.detach(st)
  st.placer:forget()
  if st.live then
    st.live:detach()
    st.live = nil
  end
  if st.group then
    pcall(api.nvim_del_augroup_by_id, st.group)
    st.group = nil
  end
end

--- 状態を target に移す
---@param st mdview.State
---@param target "source"|"split"|"preview"
function M.set_state(st, target)
  local from = st.state
  if from == target then return end
  local src = st.src

  -- いまの状態を畳む。置く係は場所ごと忘れる（浮き窓の出入りで古い場所に置き直さないように）
  if from == "split" then
    st.placer:forget()
    -- 閉じる前に prev_win を外す。WinClosed が「使う人がプレビューの窓を閉じた」と取り違えて
    -- md だけに戻す予約をしないように（3 つ目の「プレビューだけ」に行けなかった不具合）
    local pw = st.prev_win
    st.prev_win = nil
    st.state = target
    if pw and api.nvim_win_is_valid(pw) and #api.nvim_tabpage_list_wins(0) > 1 then api.nvim_win_close(pw, true) end
  elseif from == "preview" then
    st.placer:forget()
    if st.src_win and api.nvim_win_is_valid(st.src_win) and api.nvim_win_get_buf(st.src_win) == st.prev then
      api.nvim_win_set_buf(st.src_win, src)
      if st.src_view then api.nvim_win_call(st.src_win, function()
        vim.fn.winrestview(st.src_view)
      end) end
    end
  end

  st.state = target
  if target == "source" then
    M.detach(st)
    return
  end

  ensure_prev_buf(st)
  attach_live(st)
  if target == "split" then
    st.src_win = (st.src_win and api.nvim_win_is_valid(st.src_win) and api.nvim_win_get_buf(st.src_win) == src) and st.src_win
      or vim.fn.bufwinid(src)
    if st.src_win == -1 then st.src_win = api.nvim_get_current_win() end
    st.prev_win = api.nvim_open_win(st.prev, false, { split = "right", win = st.src_win })
    setup_prev_win(st.prev_win)
    M.update(st, true)
  elseif target == "preview" then
    st.src_win = (st.src_win and api.nvim_win_is_valid(st.src_win)) and st.src_win or api.nvim_get_current_win()
    st.src_view = api.nvim_win_call(st.src_win, vim.fn.winsaveview)
    local lnum = api.nvim_win_get_cursor(st.src_win)[1]
    api.nvim_win_set_buf(st.src_win, st.prev)
    setup_prev_win(st.src_win)
    M.update(st, true)
    -- md のカーソルの段落を窓の上の方に出す
    local row = render.row_for_line(st.doc, lnum)
    api.nvim_win_call(st.src_win, function()
      vim.fn.winrestview { topline = math.max(1, row + 1 - 3), lnum = math.min(row + 1, #st.doc.lines), col = 0 }
    end)
    schedule_place(st)
  end
end

-- 色テーマが変わったら、見出しを新しい色で描き直す
api.nvim_create_autocmd("ColorScheme", {
  group = api.nvim_create_augroup("mdview_heading_color", { clear = true }),
  callback = function()
    vim.schedule(heading.invalidate)
  end,
})

-- 見出しの画像が描けたら、開いているプレビューを組み直す
heading.on_change(function()
  for _, st in pairs(states) do
    if st.state ~= "source" then M.update(st, true) end
  end
end)

--- kind（"preview" か "split"）の表示に今いれば md だけに戻り、いなければその表示へ移る。
---@param kind "preview"|"split"
---@param buf? integer md かプレビューの buffer
---@return string state 移った先
function M.show(kind, buf)
  assert(kind == "preview" or kind == "split", "kind は preview か split")
  buf = source_of(buf or api.nvim_get_current_buf())
  local st = get_state(buf)
  local target = (st.state == kind) and "source" or kind
  M.set_state(st, target)
  return target
end

--- md だけ ⇔ プレビューだけ（<leader>mp）
function M.preview(buf)
  return M.show("preview", buf)
end

--- md だけ ⇔ 横並び（<leader>ms）
function M.split(buf)
  return M.show("split", buf)
end

--- テスト用
function M._states()
  return states
end

return M
