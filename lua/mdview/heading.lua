--- 見出しを大きく見せる: 見出しの文字を PNG に描き、画像として置く。
---
--- 端末の文字の大きさは変えられない（OSC 66 は Ghostty では本文ごと消えるので送らない）ので、
--- 見出しの 1 行ぶんを tools/heading.swift（CoreText）で透明な背景の PNG に描き、
--- 他の画像と同じ Kitty Graphics の経路（送るのは 1 回・a=p で置き直し・見えない物は送らない）で出す。
---
--- 描けるまで（初回のビルド・描画の最中）と、画像が使えない時は、いままでどおり色と太字の文字で出す。
--- swift のビルドは初回だけで、できたものを ~/.cache/nvim/mdview/bin/ に置く。
--- 1 回の更新で足りない見出しはまとめて 1 回の起動で描く（起動のほうが描くより重いため）。

local image = require "mdview.image"
local media = require "mdview.media"

local M = {}

local uv = vim.uv or vim.loop

-- 描き方を変えたら上げる（キャッシュの鍵に入る）
local VERSION = "1"

local function cfg()
  return require("mdview.config").options.heading
end

--- 段（1〜6）の倍率。画像にしない段は nil
---@param level integer
---@return number?
function M.scale(level)
  local s = cfg().scale[level]
  if s and s > 1 then return s end
  return nil
end

--- 段が占める行数（倍率の切り上げ）
function M.rows(level)
  local s = M.scale(level)
  return s and math.ceil(s) or nil
end

--- 画像で見出しを出す設定・端末か
function M.enabled()
  return cfg().image ~= false and media.enabled()
end

-- ============================================================================
-- 字の族・色・1 マスの画素数
-- ============================================================================

local ghostty_font = nil

--- Ghostty の設定の font-family（最初の 1 つ）。無ければ Menlo
local function terminal_font()
  if ghostty_font then return ghostty_font end
  ghostty_font = "Menlo"
  local path = vim.env.XDG_CONFIG_HOME and (vim.env.XDG_CONFIG_HOME .. "/ghostty/config") or vim.fn.expand "~/.config/ghostty/config"
  local f = io.open(path, "r")
  if f then
    for line in f:lines() do
      local v = line:match "^%s*font%-family%s*=%s*(.-)%s*$"
      if v and v ~= "" then
        ghostty_font = v:gsub('^"(.*)"$', "%1")
        break
      end
    end
    f:close()
  end
  return ghostty_font
end

function M.font()
  local f = cfg().font
  if f == nil or f == "auto" then return terminal_font() end
  return f
end

--- 見出しの highlight group の前景色（RRGGBB）
function M.color(level)
  for _, name in ipairs { "MdViewH" .. level, "Title", "Normal" } do
    local hl = vim.api.nvim_get_hl(0, { name = name, link = false })
    if hl.fg then return string.format("%06X", hl.fg) end
  end
  return vim.o.background == "light" and "202020" or "E0E0E0"
end

--- 描く時の 1 マスの画素数。取れなければ 16x32（Retina の 8x16 相当。置く時は端末が c/r に合わせて縮める）
function M.cell()
  local o = require("mdview.config").options.image
  return image.get_cell_size(o.cell_size) or { w = 16, h = 32 }
end

-- ============================================================================
-- キャッシュの鍵と描いた結果
-- ============================================================================

--- 鍵: 文字・倍率・字の族・補う族・色・1 マスの画素数・桁数・行数（と描き方の版）
function M.key(spec)
  return vim.fn
    .sha256(table.concat({
      VERSION,
      spec.text,
      string.format("%.3f", spec.scale),
      spec.font,
      spec.fallback,
      spec.color,
      string.format("%.2f", spec.cell.w),
      string.format("%.2f", spec.cell.h),
      spec.cols,
      spec.rows,
    }, "\0"))
    :sub(1, 24)
end

--- テストでは差し替える（実行ごとに空の場所にする）
M._dir = nil
local function cache_dir()
  return M._dir or (image.cache_root() .. "/headings")
end

---@type table<string, table> 鍵 → entry（media の entry と同じ形）
local entries = {}
local queue = {}
local flush_scheduled = false
local generation = 0
local listeners = {}

--- 描けた見出しが増えるたびに 1 つ進む（render の使い回しの鍵に入れる）
function M.generation()
  return generation
end

--- 色テーマが変わった時など、見出しを組み直させる（色が鍵に入っているので描き直しになる）
function M.invalidate()
  generation = generation + 1
  for _, fn in ipairs(listeners) do
    fn()
  end
end

--- 描けた時に呼ぶ関数を足す（view が組み直しに使う）
function M.on_change(fn)
  listeners[#listeners + 1] = fn
end

local function changed()
  generation = generation + 1
  for _, fn in ipairs(listeners) do
    fn()
  end
end

local function make_ready(entry, path)
  entry.path = path
  entry.w, entry.h = image.image_dimensions(path)
  if entry.w then
    entry.id = image.new_id()
    entry.state = "ready"
  else
    entry.state = "error"
  end
end

-- ============================================================================
-- 描く道具（tools/heading.swift をビルドしたもの）
-- ============================================================================

local root = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h:h")

local function source_path()
  return root .. "/tools/heading.swift"
end

local bin_path, building = nil, nil

--- ビルド済みの道具のパスを callback に渡す（無ければビルドする。できなければ nil）
function M.ensure_binary(callback)
  if bin_path and vim.fn.executable(bin_path) == 1 then return callback(bin_path) end
  local src = source_path()
  local f = io.open(src, "rb")
  if not f then return callback(nil) end
  local hash = vim.fn.sha256(f:read "*a"):sub(1, 12)
  f:close()
  local path = image.cache_root() .. "/bin/mdview-heading-" .. hash
  if vim.fn.executable(path) == 1 then
    bin_path = path
    return callback(path)
  end
  if building then
    building[#building + 1] = callback
    return
  end
  if vim.fn.executable "swiftc" ~= 1 then return callback(nil) end
  building = { callback }
  vim.fn.mkdir(vim.fs.dirname(path), "p")
  local tmp = path .. ".part"
  vim.system({ "swiftc", "-O", src, "-o", tmp }, { text = true }, function(res)
    vim.schedule(function()
      local ok = res.code == 0 and uv.fs_rename(tmp, path)
      if ok then
        bin_path = path
      else
        os.remove(tmp)
        vim.notify_once("mdview: 見出しを描く道具をビルドできませんでした: " .. vim.trim(res.stderr or ""), vim.log.levels.WARN)
      end
      local waiters = building
      building = nil
      for _, cb in ipairs(waiters) do
        cb(ok and path or nil)
      end
    end)
  end)
end

--- 実際に描く（テストでは差し替える）。jobs = { {spec, out} }。callback(results: table<out, boolean>)
function M._runner(jobs, callback)
  M.ensure_binary(function(bin)
    if not bin then return callback {} end
    local input = {}
    for _, j in ipairs(jobs) do
      local s = j.spec
      local text = s.text:gsub("[\t\n]", " ")
      input[#input + 1] = table.concat({
        j.out,
        text,
        s.font,
        s.fallback,
        s.color,
        string.format("%.3f", s.scale),
        string.format("%.2f", s.cell.w),
        string.format("%.2f", s.cell.h),
        s.cols,
        s.rows,
      }, "\t")
    end
    vim.system({ bin }, { stdin = table.concat(input, "\n") .. "\n", text = true }, function(res)
      local results = {}
      for line in (res.stdout or ""):gmatch "[^\n]+" do
        local st, out = line:match "^(%a+)\t([^\t]+)"
        if st then results[out] = st == "ok" end
      end
      vim.schedule(function()
        callback(results)
      end)
    end)
  end)
end

local in_flight = 0

--- 描いている最中・待っている見出しがあるか（計測が待つのに使う）
function M.busy()
  return in_flight > 0 or #queue > 0
end

local function flush()
  flush_scheduled = false
  if #queue == 0 then return end
  local jobs = queue
  queue = {}
  in_flight = in_flight + 1
  M._runner(jobs, function(results)
    in_flight = in_flight - 1
    for _, j in ipairs(jobs) do
      if results[j.out] and vim.fn.filereadable(j.out) == 1 then
        make_ready(j.entry, j.out)
      else
        j.entry.state = "error"
      end
    end
    changed()
  end)
end

--- 見出しの 1 行ぶんの画像を頼む。描けていれば ready の entry、まだなら loading の entry を返す。
---@param level integer
---@param text string
---@param cols integer 画像の桁数
---@param rows integer 画像の行数
---@return table entry { state, key, id?, path?, w?, h? }
function M.request(level, text, cols, rows)
  local spec = {
    text = text,
    scale = M.scale(level) or 1,
    font = M.font(),
    fallback = cfg().fallback_font,
    color = M.color(level),
    cell = M.cell(),
    cols = cols,
    rows = rows,
  }
  local key = "heading:" .. M.key(spec)
  local entry = entries[key]
  if entry then return entry end
  entry = { state = "loading", key = key }
  entries[key] = entry
  media.register(entry)
  local out = cache_dir() .. "/" .. key:sub(9) .. ".png"
  if vim.fn.filereadable(out) == 1 then
    make_ready(entry, out)
    return entry
  end
  vim.fn.mkdir(cache_dir(), "p")
  queue[#queue + 1] = { spec = spec, out = out, entry = entry }
  if not flush_scheduled then
    flush_scheduled = true
    vim.schedule(flush)
  end
  return entry
end

--- テスト用: 覚えた状態を捨てる
function M._reset()
  entries, queue, flush_scheduled = {}, {}, false
  ghostty_font = nil
end

return M
