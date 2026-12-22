-- This file is derived from md-render.nvim's lua/md-render/image.lua
-- https://github.com/delphinus/md-render.nvim
--
-- MIT License
--
-- Copyright (c) 2026 delphinus
--
-- Permission is hereby granted, free of charge, to any person obtaining a copy
-- of this software and associated documentation files (the "Software"), to deal
-- in the Software without restriction, including without limitation the rights
-- to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
-- copies of the Software, and to permit persons to whom the Software is
-- furnished to do so, subject to the following conditions:
--
-- The above copyright notice and this permission notice shall be included in all
-- copies or substantial portions of the Software.
--
-- THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
-- IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
-- FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
-- AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
-- LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
-- OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
-- SOFTWARE.
--
-- mdview.nvim での変更（元との違い）:
--   - Mermaid / PlantUML / Obsidian / 独自のダウンロード関数 / 同期版の変換と送信を削った
--   - vendor の vim.async をやめ、vim.system のコールバックと「取得中の仕事の表」で重複を防ぐ
--   - Kitty 対応の判定から APC の問い合わせ（vim.wait で最大 250ms 止まる）を削り、環境変数だけで見る
--   - 動画の大きさを ffprobe で別に聞かず、書き出した 1 コマ目の PNG の大きさを使う
--   - GIF / 動画のコマ数を ffprobe -count_frames（全コマを復号する）で数えるのをやめた（ffmpeg の上限指定で足りる）
--   - JPEG の大きさを読む時にファイル全体を読まず、先頭 256KB から探す
--   - 置き場所に placement id（p=）を付け、同じ id で置き直すと「位置だけ動く」ようにした
--   - キャッシュの置き場所を stdpath("cache")/mdview/ に変えた

--- Kitty Graphics Protocol で端末に画像を出す。
---
--- 2 段階: transmit()（a=t、送って端末に覚えさせるだけ）→ put()（a=p、覚えた画像を置く）。
--- 一度送った画像は再送しない。置き直しは同じ i= と p= で a=p を送り直すだけ（端末が古い置き場所を消す）。
--- 端末への書き出しは nvim_ui_send（Neovim 0.12 以降）。

local M = {}

local uv = vim.uv or vim.loop
local ffi = require "ffi"

-- ============================================================================
-- 端末への書き出し（まとめて 1 回で送る）
-- ============================================================================

local _batch = nil

--- テストから書き出しを横取りするための差し替え口
M._writer = function(data)
  vim.api.nvim_ui_send(data)
end

local function term_write(data)
  if data == "" then return end
  if _batch then
    _batch[#_batch + 1] = data
    return
  end
  M._writer(data)
end
M.term_write = term_write

function M.begin_batch()
  _batch = _batch or {}
end

function M.flush_batch()
  if not _batch then return end
  local data = table.concat(_batch)
  _batch = nil
  if data ~= "" then
    -- DEC 2026（同期更新）で挟み、置き直しの途中を見せない
    M._writer("\x1b[?2026h" .. data .. "\x1b[?2026l")
  end
end

-- ============================================================================
-- 端末の 1 マスの画素数（TIOCGWINSZ）
-- ============================================================================

local _ffi_declared = false
local function ensure_ffi()
  if _ffi_declared then return end
  _ffi_declared = true
  ffi.cdef [[
    typedef struct { unsigned short row; unsigned short col; unsigned short xpixel; unsigned short ypixel; } mdview_winsize;
    int ioctl(int, unsigned long, ...);
    int open(const char *path, int flags);
    int close(int fd);
  ]]
end

local TIOCGWINSZ = (vim.fn.has "mac" == 1 or vim.fn.has "bsd" == 1) and 0x40087468 or 0x5413
local _cell = nil

--- @return { w: number, h: number }?
function M.get_cell_size(override)
  if override then return override end
  if _cell ~= nil then return _cell or nil end
  if ffi.os == "Windows" then
    _cell = false
    return nil
  end
  ensure_ffi()
  local sz = ffi.new "mdview_winsize"
  local ok = false
  for _, fd in ipairs { 2, 1, 0 } do
    if ffi.C.ioctl(fd, TIOCGWINSZ, sz) == 0 and sz.xpixel > 0 then
      ok = true
      break
    end
  end
  if not ok then
    -- Neovim 0.10 以降は TUI が別プロセスなので、制御端末を直接開いて聞く
    local fd = ffi.C.open("/dev/tty", 0)
    if fd >= 0 then
      ok = ffi.C.ioctl(fd, TIOCGWINSZ, sz) == 0 and sz.xpixel > 0
      ffi.C.close(fd)
    end
  end
  if ok and sz.col > 0 and sz.row > 0 then
    _cell = { w = sz.xpixel / sz.col, h = sz.ypixel / sz.row }
  else
    _cell = false
  end
  return _cell or nil
end

-- ============================================================================
-- ファイルの頭から画像の大きさを読む
-- ============================================================================

local function read_header(path, n)
  local f = io.open(path, "rb")
  if not f then return nil end
  local data = f:read(n)
  f:close()
  return data
end

local function be16(s, o)
  return s:byte(o) * 256 + s:byte(o + 1)
end
local function be32(s, o)
  return s:byte(o) * 16777216 + s:byte(o + 1) * 65536 + s:byte(o + 2) * 256 + s:byte(o + 3)
end
local function le16(s, o)
  return s:byte(o) + s:byte(o + 1) * 256
end
local function le24(s, o)
  return s:byte(o) + s:byte(o + 1) * 256 + s:byte(o + 2) * 65536
end

local function png_dimensions(h)
  if #h < 24 or h:sub(1, 4) ~= "\137PNG" then return nil end
  return be32(h, 17), be32(h, 21)
end

local function jpeg_dimensions(path)
  -- SOF は普通は先頭近くにある。256KB で見つからない時だけ全体を読む
  for _, n in ipairs { 262144, "*a" } do
    local f = io.open(path, "rb")
    if not f then return nil end
    local data = f:read(n)
    f:close()
    if not data or #data < 2 or data:byte(1) ~= 0xFF or data:byte(2) ~= 0xD8 then return nil end
    local pos = 3
    while pos < #data - 1 do
      if data:byte(pos) ~= 0xFF then
        pos = pos + 1
      else
        local marker = data:byte(pos + 1)
        if marker >= 0xC0 and marker <= 0xCF and marker ~= 0xC4 and marker ~= 0xC8 and marker ~= 0xCC then
          if pos + 9 <= #data then return be16(data, pos + 7), be16(data, pos + 5) end
        end
        if pos + 3 <= #data then
          pos = pos + 2 + be16(data, pos + 2)
        else
          break
        end
      end
    end
    if n == "*a" then break end
  end
  return nil
end

local function webp_dimensions(h)
  if #h < 16 or h:sub(1, 4) ~= "RIFF" or h:sub(9, 12) ~= "WEBP" then return nil end
  local chunk_type = h:sub(13, 16)
  if chunk_type == "VP8 " and #h >= 30 then
    if h:byte(24) == 0x9D and h:byte(25) == 0x01 and h:byte(26) == 0x2A then
      return bit.band(le16(h, 27), 0x3FFF), bit.band(le16(h, 29), 0x3FFF)
    end
  elseif chunk_type == "VP8L" and #h >= 26 then
    if h:byte(22) == 0x2F then
      local b = le16(h, 23) + le16(h, 25) * 65536
      return bit.band(b, 0x3FFF) + 1, bit.band(bit.rshift(b, 14), 0x3FFF) + 1
    end
  elseif chunk_type == "VP8X" and #h >= 30 then
    return le24(h, 25) + 1, le24(h, 28) + 1
  end
  return nil
end

local function gif_dimensions(h)
  if #h < 10 or h:sub(1, 3) ~= "GIF" then return nil end
  return le16(h, 7), le16(h, 9)
end

---@param path string
---@return integer? width, integer? height
function M.image_dimensions(path)
  local h = read_header(path, 32)
  if not h or #h < 4 then return nil end
  if h:sub(1, 4) == "\137PNG" then return png_dimensions(h) end
  if h:byte(1) == 0xFF and h:byte(2) == 0xD8 then return jpeg_dimensions(path) end
  if h:sub(1, 4) == "RIFF" then return webp_dimensions(h) end
  if h:sub(1, 3) == "GIF" then return gif_dimensions(h) end
  return nil
end

--- コマが 2 つ以上ある GIF か（先頭 64KB で 2 つ目の Image Descriptor を探す）
function M.is_animated_gif(path)
  local data = read_header(path, 65536)
  if not data or data:sub(1, 3) ~= "GIF" then return false end
  local first = data:find("\x2C", 14, true)
  return first ~= nil and data:find("\x2C", first + 1, true) ~= nil
end

local VIDEO_EXTENSIONS = { mp4 = true, webm = true, mov = true, avi = true, mkv = true, m4v = true }

function M.is_video_file(path)
  local ext = path:match "%.(%w+)$"
  return ext ~= nil and VIDEO_EXTENSIONS[ext:lower()] == true
end

--- 中身の頭のバイトで動画か見る（MP4 の ftyp、WebM/MKV の EBML、AVI）
function M.is_video_content(path)
  local h = read_header(path, 12)
  if not h or #h < 8 then return false end
  if h:sub(5, 8) == "ftyp" then return true end
  if h:byte(1) == 0x1A and h:byte(2) == 0x45 and h:byte(3) == 0xDF and h:byte(4) == 0xA3 then return true end
  if h:sub(1, 4) == "RIFF" and #h >= 12 and h:sub(9, 11) == "AVI" then return true end
  return false
end

function M.is_png(path)
  local h = read_header(path, 4)
  return h == "\137PNG"
end

-- ============================================================================
-- Kitty Graphics Protocol に対応した端末か
-- ============================================================================

local _kitty = nil

function M.supports_kitty()
  if _kitty ~= nil then return _kitty end
  if ffi.os == "Windows" then
    _kitty = false
  else
    local term = vim.env.TERM_PROGRAM
    _kitty = term == "ghostty"
      or term == "kitty"
      or term == "WezTerm"
      or vim.env.KITTY_WINDOW_ID ~= nil
      or vim.env.GHOSTTY_RESOURCES_DIR ~= nil
      or vim.env.WEZTERM_EXECUTABLE ~= nil
  end
  return _kitty
end

function M.is_ghostty()
  return vim.env.TERM_PROGRAM == "ghostty" or vim.env.GHOSTTY_RESOURCES_DIR ~= nil
end

--- テスト用
function M._set_kitty(v)
  _kitty = v
end

-- ============================================================================
-- 取得中の仕事（同じものを二重に取りに行かない）
-- ============================================================================

local _in_flight = {}

--- key の仕事が走っていれば相乗りし、無ければ start(done) で始める。
--- done(...) で待っていた全員に同じ答えを返す。
local function shared_work(key, start, callback)
  local waiters = _in_flight[key]
  if waiters then
    waiters[#waiters + 1] = callback
    return
  end
  waiters = { callback }
  _in_flight[key] = waiters
  start(function(...)
    _in_flight[key] = nil
    for _, cb in ipairs(waiters) do
      cb(...)
    end
  end)
end

local function system(cmd, opts, on_exit)
  local ok, err = pcall(vim.system, cmd, opts, function(res)
    vim.schedule(function()
      on_exit(res)
    end)
  end)
  if not ok then
    vim.schedule(function()
      on_exit { code = -1, stderr = tostring(err) }
    end)
  end
end

-- ============================================================================
-- URL の画像の取得とキャッシュ
-- ============================================================================

function M.is_url(s)
  return s:match "^https?://" ~= nil
end

--- バッジ・小さなアイコンの URL（画像として大きく出す価値が無い）
local BADGE_PATTERNS = {
  "img%.shields%.io",
  "badge%.fury%.io",
  "badgen%.net",
  "badges%.gitter%.im",
  "coveralls%.io/repos",
  "codecov%.io",
  "github%.com/.*badge",
}

function M.is_badge_url(url)
  for _, pat in ipairs(BADGE_PATTERNS) do
    if url:match(pat) then return true end
  end
  return false
end

function M.cache_root()
  return vim.fn.stdpath "cache" .. "/mdview"
end

local function ensure_dir(dir)
  if vim.fn.isdirectory(dir) == 0 then vim.fn.mkdir(dir, "p") end
  return dir
end

--- URL からキャッシュのファイル名を作る。sha256 の頭 16 桁 + 拡張子（? 以降は見ない）。
--- Qiita の画像（https://qiita-image-store.s3.ap-northeast-1.amazonaws.com/0/<user>/<uuid>.png）も同じ形。
---@param url string
---@return string
function M.cache_key(url)
  local hash = vim.fn.sha256(url):sub(1, 16)
  local path = url:gsub("[?#].*$", "")
  local ext = path:match "%.(%w+)$"
  if not ext or #ext > 5 then ext = "img" end
  return hash .. "." .. ext:lower()
end

function M.url_cache_path(url)
  return M.cache_root() .. "/images/" .. M.cache_key(url)
end

local function usable(path)
  return vim.fn.filereadable(path) == 1 and (M.image_dimensions(path) ~= nil or M.is_video_content(path))
end

--- 取得済みならそのパスを返す（取りには行かない）
function M.get_cached(url)
  local p = M.url_cache_path(url)
  if usable(p) then return p end
  return nil
end

--- URL を取得してキャッシュに置く。callback(path?)
function M.download_async(url, callback)
  if M.is_badge_url(url) then
    callback(nil)
    return
  end
  local cached = M.get_cached(url)
  if cached then
    callback(cached)
    return
  end
  local dest = M.url_cache_path(url)
  ensure_dir(vim.fs.dirname(dest))
  shared_work(dest, function(done)
    -- 途中で切れたファイルをキャッシュと取り違えないよう、別名に落としてから移す
    local tmp = dest .. ".part"
    system(
      { "curl", "-sfL", "--max-time", "30", "--max-filesize", "104857600", "-o", tmp, url },
      { text = true },
      function(res)
        if res.code == 0 and usable(tmp) then
          uv.fs_rename(tmp, dest)
          done(dest)
        else
          os.remove(tmp)
          done(nil)
        end
      end
    )
  end, callback)
end

-- ============================================================================
-- PNG への変換（Kitty の f=100 は PNG だけ）
-- ============================================================================

local MAX_CONVERT_DIM = 2000

local function converted_cache_path(src)
  local mtime = vim.fn.getftime(src)
  if mtime < 0 then return nil end
  local hash = vim.fn.sha256(src):sub(1, 16)
  return string.format("%s/converted/%s_%d_%d.png", M.cache_root(), hash, mtime, MAX_CONVERT_DIM)
end

--- 変換の命令。sips の -Z は小さい画像を拡大してしまう（1200x800 が 2000x1333 になる）ので、
--- 上限を超える時だけ付ける（元の md-render は常に付けていた）。
function M.convert_cmd(src, dst)
  local dim = tostring(MAX_CONVERT_DIM)
  if vim.fn.has "mac" == 1 and vim.fn.executable "sips" == 1 then
    local w, h = M.image_dimensions(src)
    if w and h and math.max(w, h) <= MAX_CONVERT_DIM then return { "sips", "-s", "format", "png", src, "--out", dst } end
    return { "sips", "-s", "format", "png", "-Z", dim, src, "--out", dst }
  elseif vim.fn.executable "ffmpeg" == 1 then
    return {
      "ffmpeg",
      "-y",
      "-loglevel",
      "error",
      "-i",
      src,
      "-frames:v",
      "1",
      "-vf",
      "scale='min(" .. dim .. ",iw)':'min(" .. dim .. ",ih)':force_original_aspect_ratio=decrease",
      dst,
    }
  end
end

--- PNG ならそのまま、JPEG / WebP / 静止 GIF なら PNG に変換してキャッシュに置く。callback(png_path?)
function M.ensure_png_async(path, callback)
  if M.is_png(path) then
    callback(path)
    return
  end
  local dst = converted_cache_path(path)
  if not dst then
    callback(nil)
    return
  end
  if vim.fn.filereadable(dst) == 1 then
    callback(dst)
    return
  end
  local tmp = dst .. ".part.png"
  local cmd = M.convert_cmd(path, tmp)
  if not cmd then
    callback(nil)
    return
  end
  ensure_dir(vim.fs.dirname(dst))
  shared_work(dst, function(done)
    system(cmd, { text = true }, function(res)
      if res.code == 0 and vim.fn.filereadable(tmp) == 1 then
        uv.fs_rename(tmp, dst)
        done(dst)
      else
        os.remove(tmp)
        done(nil)
      end
    end)
  end, callback)
end

-- ============================================================================
-- GIF / 動画のコマ（ffmpeg で PNG に分けてキャッシュ）
-- ============================================================================

function M.frames_dir(path)
  local hash = vim.fn.sha256(path):sub(1, 16)
  return M.cache_root() .. "/frames/" .. hash
end

--- 書き出し済みで、元より新しいコマがあれば返す
function M.get_cached_frames(path)
  local dir = M.frames_dir(path)
  local frames = vim.fn.glob(dir .. "/frame_*.png", false, true)
  if #frames == 0 then return nil end
  table.sort(frames)
  if vim.fn.getftime(path) > vim.fn.getftime(frames[1]) then
    vim.fn.delete(dir, "rf")
    return nil
  end
  return frames
end

function M.frame_extract_cmd(path, dir, fps, max_frames)
  -- -vsync / -fps_mode は付けない（fps フィルタで足り、どちらも使えない版の ffmpeg がある。元の注記どおり）
  return {
    "ffmpeg",
    "-y",
    "-loglevel",
    "error",
    "-i",
    path,
    "-vf",
    "fps=" .. fps .. ",scale='min(480,iw)':'min(480,ih)':force_original_aspect_ratio=decrease",
    "-frames:v",
    tostring(max_frames),
    dir .. "/frame_%04d.png",
  }
end

--- コマに分ける。callback(frames?)
function M.extract_frames_async(path, fps, max_frames, callback)
  local cached = M.get_cached_frames(path)
  if cached then
    callback(cached)
    return
  end
  if vim.fn.executable "ffmpeg" ~= 1 then
    callback(nil)
    return
  end
  local dir = M.frames_dir(path)
  shared_work("frames:" .. dir, function(done)
    ensure_dir(dir)
    system(M.frame_extract_cmd(path, dir, fps, max_frames), { text = true }, function(res)
      local frames = vim.fn.glob(dir .. "/frame_*.png", false, true)
      table.sort(frames)
      if res.code ~= 0 or #frames == 0 then
        vim.notify_once("mdview: ffmpeg でコマに分けられませんでした: " .. vim.trim(res.stderr or ""), vim.log.levels.WARN)
        vim.fn.delete(dir, "rf")
        done(nil)
      else
        done(frames)
      end
    end)
  end, callback)
end

-- ============================================================================
-- 送る・置く・消す
-- ============================================================================

local _next_id = 100
local _sent = {} -- image id → png path（送り済み）

function M.new_id()
  _next_id = _next_id + 1
  return _next_id
end

--- 送り済みか
function M.is_sent(id)
  return _sent[id] ~= nil
end

--- PNG を端末に送って覚えさせる（a=t、表示はしない）。同じ id は二度送らない。
function M.transmit(id, png_path)
  if _sent[id] then return end
  _sent[id] = png_path
  term_write(string.format("\x1b_Ga=t,f=100,t=f,i=%d,q=2;%s\x1b\\", id, vim.base64.encode(png_path)))
end

--- 窓の中の位置（row, col は表示の行・桁。0 始まり）に置く。
--- 同じ (id, pid) で呼び直すと、端末は前の置き場所を消して置き直す（＝位置だけ動く）。
--- 見えている範囲からはみ出す分は x/y/w/h で切り取る。
---@return boolean placed 置いたか（見えていなければ false）
--- 浮き窓の枠の上と左の幅（枠が無ければ 0, 0）。元の md-render の put_image の枠の扱いを関数にしたもの
function M.border_offset(win)
  local top, _, _, left = M.border_sizes(win)
  return top, left
end

--- 浮き窓の枠の幅（上・右・下・左）。枠が無ければ全部 0
function M.border_sizes(win)
  local ok, c = pcall(vim.api.nvim_win_get_config, win)
  if not ok or not c.border then return 0, 0, 0, 0 end
  local b = c.border
  if type(b) == "string" then
    if b == "none" or b == "" then return 0, 0, 0, 0 end
    return 1, 1, 1, 1
  end
  local function part(i)
    local v = b[(i - 1) % #b + 1]
    if type(v) == "table" then v = v[1] end
    return v and v ~= "" and 1 or 0
  end
  return part(2), part(4), part(6), part(8)
end

--- 窓の中で少しでも見えるか（見えない画像は送りもしない）
---@return table? wininfo 見えるなら getwininfo の結果
function M.visible(win, row, col, cols, rows)
  if not vim.api.nvim_win_is_valid(win) then return nil end
  local info = vim.fn.getwininfo(win)[1]
  if not info then return nil end
  local topline = info.topline - 1
  local leftcol = info.leftcol or 0
  if row + rows - 1 < topline or row >= topline + info.height then return nil end
  if col + cols - 1 < leftcol or col >= leftcol + info.width - (info.textoff or 0) then return nil end
  return info
end

--- 画面のどこに、どれだけ（切り取り込みで）置くかを求める。見えなければ nil。
--- 返り値の row / col は画面の 1 始まりの位置、rows / cols は切り取った後のマス数。
function M.rect(win, row, col, cols, rows, img_w, img_h)
  local info = M.visible(win, row, col, cols, rows)
  if not info then return nil end
  local height = info.height
  local topline = info.topline - 1
  local leftcol = info.leftcol or 0
  local textoff = info.textoff or 0
  local visible_text_cols = info.width - textoff

  local vrow = row - topline
  local vcol = col - leftcol
  local sx, sy, sw, sh
  if vcol < 0 then
    local hidden = -vcol
    sx = math.floor(img_w * hidden / cols)
    sw = img_w - sx
    cols = cols - hidden
    vcol = 0
  end
  if vrow < 0 then
    local hidden = -vrow
    sy = math.floor(img_h * hidden / rows)
    sh = img_h - sy
    rows = rows - hidden
    vrow = 0
  end
  local winbar = (vim.wo[win].winbar ~= "") and 1 or 0
  local visible_rows = height - vrow
  if rows > visible_rows then
    sh = math.floor((sh or img_h) * visible_rows / rows)
    rows = visible_rows
  end
  local visible_cols = visible_text_cols - vcol
  if cols > visible_cols then
    sw = math.floor((sw or img_w) * visible_cols / cols)
    cols = visible_cols
  end
  if rows <= 0 or cols <= 0 then return nil end

  -- 一部でも切り取るなら x/y/w/h を全部付ける（一部だけだと無視する端末がある。元の注記どおり）
  local crop = ""
  if sx or sy or sw or sh then crop = string.format(",x=%d,y=%d,w=%d,h=%d", sx or 0, sy or 0, sw or img_w, sh or img_h) end

  -- 枠のある浮き窓（telescope のプレビュー欄など）は、winrow/wincol が枠の外の角を指すので枠の分ずらす
  local btop, bleft = M.border_offset(win)
  local screen_row = info.winrow + vrow + winbar + btop
  local screen_col = info.wincol + vcol + textoff + bleft
  return { row = screen_row, col = screen_col, rows = rows, cols = cols, crop = crop }
end

--- M.rect で求めた場所に置く。同じ (id, pid) で呼び直すと端末は前の置き場所を消して置き直す
function M.put_rect(id, pid, r, opts)
  opts = opts or {}
  local cols, rows, crop = r.cols, r.rows, r.crop
  local msg
  if opts.retransmit and _sent[id] then
    msg = string.format(
      "\x1b_Ga=T,f=100,t=f,i=%d,p=%d,c=%d,r=%d%s,C=1,q=2;%s\x1b\\",
      id,
      pid,
      cols,
      rows,
      crop,
      vim.base64.encode(_sent[id])
    )
  else
    msg = string.format("\x1b_Ga=p,i=%d,p=%d,c=%d,r=%d%s,C=1,q=2\x1b\\", id, pid, cols, rows, crop)
  end
  -- カーソルを保存 → 移動 → 置く → 戻す
  term_write("\x1b7\x1b[" .. r.row .. ";" .. r.col .. "H" .. msg .. "\x1b8")
  return true
end

--- 窓の中の位置（row, col は表示の行・桁。0 始まり）に置く。見えなければ置かずに false
function M.put(id, pid, win, row, col, cols, rows, img_w, img_h, opts)
  local r = M.rect(win, row, col, cols, rows, img_w, img_h)
  if not r then return false end
  return M.put_rect(id, pid, r, opts)
end

--- 置き場所 1 つを消す（送った画像は端末に残す。小文字の d=i）
function M.unplace(id, pid)
  term_write(string.format("\x1b_Ga=d,d=i,i=%d,p=%d,q=2\x1b\\", id, pid))
end

--- 送った画像を全部、端末から消す（終了時）
function M.delete_all()
  if next(_sent) == nil then return end
  term_write "\x1b_Ga=d,d=A,q=2\x1b\\"
  _sent = {}
end

return M
