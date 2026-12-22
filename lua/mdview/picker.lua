--- 画像を選んで md に挿入する（<leader>mi / :MdViewImage）。
---
--- 候補は md のある git repo の中の画像全部（.gitignore に従い、node_modules は除く）。
--- git repo の外なら md のフォルダ以下。
--- telescope があれば一覧＋右に 1 枚プレビュー（Kitty Graphics）、無ければ vim.ui.select（プレビュー無し）。
--- telescope は呼ばれた時に初めて require する。
---
--- プレビューは ~/.cache/nvim/mdview/thumbs/ の縮小画像を使い、描くのは常に 1 枚。
--- カーソルを速く動かした時は最後の 1 枚だけ描く（debounce）。

local image = require "mdview.image"

local M = {}

local uv = vim.uv or vim.loop

M.EXTS = { png = true, jpg = true, jpeg = true, gif = true, webp = true }
-- プレビューの縮小画像の長い辺（px）
M.THUMB_MAX = 640
-- カーソル移動から描くまで待つ時間（ms）
M.DEBOUNCE_MS = 60

local function is_image(path)
  local ext = path:match "%.([%w]+)$"
  return ext ~= nil and M.EXTS[ext:lower()] == true
end

-- ============================================================================
-- 候補
-- ============================================================================

--- md のある git repo の root（無ければ nil）
--- .git（worktree ではファイル）を上にたどって探す。git を起動しない分だけ速い（約 10ms）
function M.git_root(dir)
  local root = vim.fs.root(dir, ".git")
  return root and vim.fs.normalize(root) or nil
end

--- 候補の画像を列挙する。
---@param md_path string md の絶対パス
---@return string[] paths 画像の絶対パス（root からの相対の順に並ぶ）
---@return string root 探した場所
function M.candidates(md_path)
  local dir = vim.fs.dirname(md_path)
  local root = M.git_root(dir)
  local out = {}
  if root then
    -- 追跡中＋未追跡（.gitignore に従う）
    local res = vim
      .system({ "git", "-C", root, "ls-files", "-z", "--cached", "--others", "--exclude-standard" }, { text = true })
      :wait()
    local seen = {}
    for rel in (res.stdout or ""):gmatch "[^%z]+" do
      if is_image(rel) and not rel:find("node_modules/", 1, true) and not seen[rel] then
        seen[rel] = true
        local abs = root .. "/" .. rel
        -- 消したがまだ index にある物は除く
        if uv.fs_stat(abs) then out[#out + 1] = abs end
      end
    end
  else
    root = dir
    for name, kind in vim.fs.dir(dir, {
      depth = 20,
      skip = function(d)
        local base = vim.fs.basename(d)
        return base ~= "node_modules" and base:sub(1, 1) ~= "."
      end,
    }) do
      if kind == "file" and is_image(name) then out[#out + 1] = dir .. "/" .. name end
    end
  end
  table.sort(out)
  return out, root
end

-- ============================================================================
-- 相対パスと挿入する文字列
-- ============================================================================

local function split(p)
  local t = {}
  for part in vim.fs.normalize(p):gmatch "[^/]+" do
    t[#t + 1] = part
  end
  return t
end

--- from_dir から target への相対パス（上の階層は ../）
function M.relpath(from_dir, target)
  local a, b = split(from_dir), split(target)
  local i = 1
  while i <= #a and i <= #b and a[i] == b[i] do
    i = i + 1
  end
  local parts = {}
  for _ = i, #a do
    parts[#parts + 1] = ".."
  end
  for j = i, #b do
    parts[#parts + 1] = b[j]
  end
  return table.concat(parts, "/")
end

--- 挿入する文字列: ![<拡張子を除いたファイル名>](<md からの相対パス>)
function M.markdown(md_path, image_path)
  local rel = M.relpath(vim.fs.dirname(md_path), image_path)
  -- 空白や括弧を含むパスは <> で囲む（CommonMark）
  if rel:find "[%s()<>]" then rel = "<" .. rel .. ">" end
  local name = vim.fn.fnamemodify(image_path, ":t:r")
  name = name:gsub("[%[%]]", "\\%0")
  return "![" .. name .. "](" .. rel .. ")"
end

--- buf のカーソル位置（win の）に text を入れ、カーソルを入れた文字の後ろに置く。
--- mode が "i" の時は入れた後に挿入モードに戻す。
--- normal の時はカーソルの文字の後ろ（a と同じ位置）、insert の時はカーソルの位置に入れる。
function M.insert(buf, win, text, mode)
  local row, col = unpack(vim.api.nvim_win_get_cursor(win))
  local line = vim.api.nvim_buf_get_lines(buf, row - 1, row, false)[1] or ""
  if mode ~= "i" and #line > 0 then
    -- カーソルの文字（多バイトを含む）の後ろ
    local ch = line:sub(col + 1):match "^[%z\1-\127\194-\244][\128-\191]*" or ""
    col = col + #ch
  end
  vim.api.nvim_buf_set_text(buf, row - 1, col, row - 1, col, { text })
  local endcol = col + #text
  if mode == "i" then
    vim.api.nvim_win_set_cursor(win, { row, endcol })
    vim.cmd "startinsert"
    -- startinsert は行末で 1 つ手前に止まるので、最後に置き直す
    vim.schedule(function()
      if vim.api.nvim_win_is_valid(win) then pcall(vim.api.nvim_win_set_cursor, win, { row, endcol }) end
    end)
  else
    vim.api.nvim_win_set_cursor(win, { row, math.max(0, endcol - 1) })
  end
end

-- ============================================================================
-- プレビュー（縮小画像を 1 枚だけ置く）
-- ============================================================================

function M.thumbs_dir()
  return image.cache_root() .. "/thumbs"
end

local thumbs = {} -- 元の絶対パス → { state, png, w, h, id }
local waiting = {} -- 縮小中の元のパス → callback の並び

--- 縮小画像を用意して callback(t) を呼ぶ（t.state は "ready" か "error"）
function M.thumb(path, callback)
  local t = thumbs[path]
  local stat = uv.fs_stat(path)
  local mtime = stat and stat.mtime.sec or -1
  if t and t.mtime == mtime and t.state ~= "loading" then return callback(t) end
  if waiting[path] then
    table.insert(waiting[path], callback)
    return
  end
  t = { state = "loading", mtime = mtime }
  thumbs[path] = t
  local function done(png)
    if png then
      t.png = png
      t.w, t.h = image.image_dimensions(png)
      t.id = image.new_id()
      t.state = t.w and "ready" or "error"
    else
      t.state = "error"
    end
    local cbs = waiting[path] or {}
    waiting[path] = nil
    for _, cb in ipairs(cbs) do
      cb(t)
    end
  end
  waiting[path] = { callback }
  if mtime < 0 then return done(nil) end
  local w, h = image.image_dimensions(path)
  -- 小さい PNG は縮小しないでそのまま使う
  if image.is_png(path) and w and h and math.max(w, h) <= M.THUMB_MAX then return done(path) end
  local dir = M.thumbs_dir()
  vim.fn.mkdir(dir, "p")
  local out = string.format("%s/%s_%d_%d.png", dir, vim.fn.sha256(path):sub(1, 16), mtime, M.THUMB_MAX)
  if uv.fs_stat(out) then return done(out) end
  local tmp = out .. ".part.png"
  local cmd
  local big = not (w and h) or math.max(w, h) > M.THUMB_MAX
  if vim.fn.has "mac" == 1 and vim.fn.executable "sips" == 1 then
    -- sips の -Z は小さい画像を拡大するので、大きい時だけ付ける
    cmd = { "sips", "-s", "format", "png" }
    if big then vim.list_extend(cmd, { "-Z", tostring(M.THUMB_MAX) }) end
    vim.list_extend(cmd, { path, "--out", tmp })
  elseif vim.fn.executable "ffmpeg" == 1 then
    local d = tostring(M.THUMB_MAX)
    cmd = {
      "ffmpeg",
      "-y",
      "-loglevel",
      "error",
      "-i",
      path,
      "-frames:v",
      "1",
      "-vf",
      "scale='min(" .. d .. ",iw)':'min(" .. d .. ",ih)':force_original_aspect_ratio=decrease",
      tmp,
    }
  else
    return done(nil)
  end
  vim.system(cmd, { text = true }, function(res)
    vim.schedule(function()
      if res.code == 0 and uv.fs_stat(tmp) then
        uv.fs_rename(tmp, out)
        done(out)
      else
        os.remove(tmp)
        done(nil)
      end
    end)
  end)
end

--- プレビュー欄 1 つぶんの係。置くのは常に 1 枚。
---@class mdview.ImagePreview
local Preview = {}
Preview.__index = Preview

function M.new_preview()
  local self = setmetatable({ placed = nil, timer = uv.new_timer(), want = nil }, Preview)
  -- プレビュー欄の窓が消えた・隠れた時（端末を狭めて telescope が配置を組み直した時など。
  -- その時 teardown は呼ばれない）に、置いていた 1 枚を消す
  self.group = vim.api.nvim_create_augroup("mdview_picker_preview_" .. tostring(self):gsub("%W", ""), { clear = true })
  vim.api.nvim_create_autocmd({ "WinClosed", "WinResized", "VimResized" }, {
    group = self.group,
    callback = function()
      vim.schedule(function()
        self:check()
      end)
    end,
  })
  return self
end

--- 置いた窓が無い・隠れているなら、置いていた 1 枚を消す
function Preview:check()
  if not self.placed then return end
  local w = self.placed_win
  local alive = w and vim.api.nvim_win_is_valid(w)
  if alive then
    local ok, c = pcall(vim.api.nvim_win_get_config, w)
    alive = ok and not c.hide
  end
  if not alive then
    image.begin_batch()
    self:unplace()
    image.flush_batch()
  end
end

--- 置いている 1 枚を消す
function Preview:unplace()
  if self.placed then
    image.unplace(self.placed, 1)
    self.placed = nil
  end
end

--- path をプレビュー欄 win に出す（debounce してから）。buf は win に映す空の buffer
function Preview:show(path, win, buf)
  self.want = { path = path, win = win, buf = buf }
  self.timer:stop()
  self.timer:start(
    M.DEBOUNCE_MS,
    0,
    vim.schedule_wrap(function()
      self:_draw()
    end)
  )
end

function Preview:_draw()
  local want = self.want
  if not want or not vim.api.nvim_win_is_valid(want.win) then return end
  local w, h = image.image_dimensions(want.path)
  local stat = uv.fs_stat(want.path)
  local info = string.format(
    "%s  %s  %s",
    vim.fn.fnamemodify(want.path, ":t"),
    (w and h) and (w .. "x" .. h) or "?",
    stat and string.format("%.0fKB", stat.size / 1024) or ""
  )
  local height = vim.api.nvim_win_get_height(want.win)
  local lines = { info }
  for _ = 2, height do
    lines[#lines + 1] = ""
  end
  if vim.api.nvim_buf_is_valid(want.buf) then
    vim.bo[want.buf].modifiable = true
    vim.api.nvim_buf_set_lines(want.buf, 0, -1, false, lines)
    vim.bo[want.buf].modifiable = false
  end
  if not image.supports_kitty() then return end
  M.thumb(want.path, function(t)
    -- 縮小を待つ間に別の画像へ移っていたら描かない（最後の 1 枚だけ描く）
    if self.want ~= want or t.state ~= "ready" then return end
    if not vim.api.nvim_win_is_valid(want.win) then return end
    local width = vim.api.nvim_win_get_width(want.win)
    local cell = image.get_cell_size(require("mdview.config").options.image.cell_size)
    local cols, rows = require("mdview.render").image_cells(t.w, t.h, math.max(1, width - 1), math.max(1, height - 2), cell)
    vim.cmd.redraw()
    image.begin_batch()
    -- 前の 1 枚を消してから置く（同じ画像なら置き直しになるだけ）
    if self.placed and self.placed ~= t.id then image.unplace(self.placed, 1) end
    image.transmit(t.id, t.png)
    if image.put(t.id, 1, want.win, 2, 0, cols, rows, t.w, t.h) then
      self.placed = t.id
      self.placed_win = want.win
    else
      self.placed = nil
    end
    image.flush_batch()
    if self.on_drawn then self.on_drawn(t) end
  end)
end

function Preview:close()
  self.want = nil
  if self.group then
    pcall(vim.api.nvim_del_augroup_by_id, self.group)
    self.group = nil
  end
  if self.timer then
    self.timer:stop()
    if not self.timer:is_closing() then self.timer:close() end
    self.timer = nil
  end
  image.begin_batch()
  self:unplace()
  image.flush_batch()
end

-- ============================================================================
-- 選ぶ
-- ============================================================================

--- 画像を選んで入れる。
---@param opts? { mode?: "n"|"i", buf?: integer, win?: integer, on_preview?: fun(preview) }
function M.pick(opts)
  opts = opts or {}
  local buf = opts.buf or vim.api.nvim_get_current_buf()
  local win = opts.win or vim.api.nvim_get_current_win()
  local mode = opts.mode or (vim.api.nvim_get_mode().mode:sub(1, 1) == "i" and "i" or "n")
  local md_path = vim.api.nvim_buf_get_name(buf)
  if md_path == "" then
    vim.notify("mdview: 名前の無い buffer には画像を入れられません", vim.log.levels.WARN)
    return
  end
  md_path = vim.fs.normalize(vim.fn.fnamemodify(md_path, ":p"))
  local paths, root = M.candidates(md_path)
  if #paths == 0 then
    vim.notify("mdview: 画像が見つかりません: " .. root, vim.log.levels.INFO)
    return
  end
  local function choose(path)
    if not path then
      if mode == "i" then vim.cmd "startinsert" end
      return
    end
    if not vim.api.nvim_win_is_valid(win) then return end
    vim.api.nvim_set_current_win(win)
    M.insert(buf, win, M.markdown(md_path, path), mode)
  end
  local function display(p)
    return M.relpath(root, p)
  end

  -- 選んでいる間は、mdview のプレビューの画像を全部隠す（Kitty の画像は浮き窓より手前に描かれるため）。
  -- 旗ではなく条件で止める: 開いている最中（starting）か、prompt の buffer が有効な間だけ。
  -- 途中で error になっても、条件が崩れて次に置く時に自然に戻る。
  local media = require "mdview.media"
  local starting, prompt = true, nil
  local function picking()
    return starting or (prompt ~= nil and vim.api.nvim_buf_is_valid(prompt))
  end
  local function done_starting()
    starting = false
    media.refresh()
  end
  media.set_suspender(picking)

  local ok = pcall(require, "telescope.pickers")
  if not ok or opts.no_telescope then
    vim.ui.select(paths, { prompt = "画像", format_item = display }, function(choice)
      done_starting()
      choose(choice)
    end)
    return "select"
  end

  local preview = M.new_preview()
  local ok_find, err = pcall(function()
    local pickers = require "telescope.pickers"
    local finders = require "telescope.finders"
    local conf = require("telescope.config").values
    local actions = require "telescope.actions"
    local action_state = require "telescope.actions.state"
    local previewers = require "telescope.previewers"

    local preview_buf
    local previewer = previewers.Previewer:new {
      title = "画像",
      setup = function()
        return {}
      end,
      preview_fn = function(_, entry, status)
        local pwin = status.layout and status.layout.preview and status.layout.preview.winid or status.preview_win
        if not (pwin and vim.api.nvim_win_is_valid(pwin)) then return end
        if not (preview_buf and vim.api.nvim_buf_is_valid(preview_buf)) then
          preview_buf = vim.api.nvim_create_buf(false, true)
          vim.bo[preview_buf].bufhidden = "wipe"
        end
        if vim.api.nvim_win_get_buf(pwin) ~= preview_buf then vim.api.nvim_win_set_buf(pwin, preview_buf) end
        preview:show(entry.value, pwin, preview_buf)
      end,
      -- telescope は picker を閉じる時に必ず teardown を呼ぶ
      teardown = function()
        preview:close()
      end,
    }
    if opts.on_preview then opts.on_preview(preview) end

    local picker = pickers.new({}, {
      prompt_title = "画像を入れる（" .. vim.fn.fnamemodify(root, ":t") .. "）",
      initial_mode = require("mdview.config").options.picker.initial_mode,
      finder = finders.new_table {
        results = paths,
        entry_maker = function(p)
          local d = display(p)
          return { value = p, display = d, ordinal = d }
        end,
      },
      sorter = conf.generic_sorter {},
      previewer = previewer,
      attach_mappings = function(prompt_bufnr)
        prompt = prompt_bufnr
        -- 閉じたら（prompt が消えたら）止める条件が崩れるので、すぐ置き直す
        vim.api.nvim_create_autocmd({ "BufWipeout", "BufUnload" }, {
          buffer = prompt_bufnr,
          once = true,
          callback = function()
            preview:close()
            vim.schedule(media.refresh)
          end,
        })
        actions.select_default:replace(function()
          local entry = action_state.get_selected_entry()
          actions.close(prompt_bufnr)
          vim.schedule(function()
            choose(entry and entry.value)
          end)
        end)
        return true
      end,
    })
    picker:find()
    return picker
  end)
  done_starting()
  if not ok_find then
    preview:close()
    error(err, 0)
  end
  return "telescope", err
end

--- テスト用
function M._reset()
  thumbs, waiting = {}, {}
end

return M
