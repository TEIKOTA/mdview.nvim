local picker = require "mdview.picker"
local image = require "mdview.image"
local test, eq, ok = T.test, T.eq, T.ok
local api = vim.api

local function write_png(path, w, h)
  local function be32(n)
    return string.char(bit.band(bit.rshift(n, 24), 255), bit.band(bit.rshift(n, 16), 255), bit.band(bit.rshift(n, 8), 255), bit.band(n, 255))
  end
  vim.fn.mkdir(vim.fs.dirname(path), "p")
  local f = assert(io.open(path, "wb"))
  f:write("\137PNG\r\n\26\n" .. be32(13) .. "IHDR" .. be32(w) .. be32(h) .. string.rep("\0", 8))
  f:close()
end

local function touch(path)
  vim.fn.mkdir(vim.fs.dirname(path), "p")
  vim.fn.writefile({ "x" }, path)
end

--- 試しの repo: 追跡中・未追跡・.gitignore・node_modules・画像でない物
local function make_repo()
  local root = vim.fs.normalize(vim.fn.resolve(vim.fn.tempname()))
  vim.fn.mkdir(root, "p")
  local function git(...)
    local r = vim.system({ "git", "-C", root, ... }, { text = true }):wait()
    assert(r.code == 0, r.stderr)
  end
  git("init", "-q")
  touch(root .. "/.gitignore")
  vim.fn.writefile({ "ignored/", "*.tmp.png" }, root .. "/.gitignore")
  write_png(root .. "/images/a.png", 10, 10)
  touch(root .. "/images/b.JPG")
  touch(root .. "/qiita/public/post.md")
  touch(root .. "/notes.txt")
  git("add", ".")
  git("-c", "user.name=t", "-c", "user.email=t@example.com", "commit", "-q", "-m", "init")
  touch(root .. "/new.webp") -- 未追跡（ignore されていない）
  touch(root .. "/ignored/c.png")
  touch(root .. "/x.tmp.png")
  touch(root .. "/node_modules/pkg/d.png")
  touch(root .. "/qiita/public/anim.gif")
  return root
end

test("候補: repo の中の画像全部（未追跡を含み、.gitignore と node_modules を除く）", function()
  local root = make_repo()
  local paths, r = picker.candidates(root .. "/qiita/public/post.md")
  eq(r, root)
  local rel = {}
  for _, p in ipairs(paths) do
    rel[#rel + 1] = picker.relpath(root, p)
  end
  eq(rel, { "images/a.png", "images/b.JPG", "new.webp", "qiita/public/anim.gif" })
end)

test("候補: git repo の外なら md のフォルダ以下（node_modules と隠しフォルダを除く）", function()
  local dir = vim.fs.normalize(vim.fn.resolve(vim.fn.tempname()))
  touch(dir .. "/post.md")
  touch(dir .. "/a.png")
  touch(dir .. "/sub/b.jpeg")
  touch(dir .. "/node_modules/c.png")
  touch(dir .. "/.cache/d.png")
  local paths, root = picker.candidates(dir .. "/post.md")
  eq(root, dir)
  eq(paths, { dir .. "/a.png", dir .. "/sub/b.jpeg" })
end)

test("相対パス: 同じ階層・下・md より上の階層", function()
  eq(picker.relpath("/r/qiita/public", "/r/qiita/public/a.png"), "a.png")
  eq(picker.relpath("/r/qiita/public", "/r/qiita/public/img/a.png"), "img/a.png")
  eq(picker.relpath("/r/qiita/public", "/r/images/a.png"), "../../images/a.png")
  eq(picker.relpath("/r/qiita/public/", "/r/qiita/x/a.png"), "../x/a.png")
end)

test("挿入する文字列: ![拡張子を除いたファイル名](md からの相対パス)", function()
  eq(picker.markdown("/r/qiita/public/post.md", "/r/images/bear-still.png"), "![bear-still](../../images/bear-still.png)")
  eq(picker.markdown("/r/a.md", "/r/my photo.jpg"), "![my photo](<my photo.jpg>)")
  eq(picker.markdown("/r/a.md", "/r/x[1].png"), "![x\\[1\\]](x[1].png)")
end)

test("挿入: normal はカーソルの文字の後ろ、insert はカーソルの位置、空の行はそのまま", function()
  vim.cmd "silent! only | enew!"
  local buf, win = api.nvim_get_current_buf(), api.nvim_get_current_win()
  api.nvim_buf_set_lines(buf, 0, -1, false, { "あいう", "" })
  api.nvim_win_set_cursor(win, { 1, #"あ" })
  picker.insert(buf, win, "![x](x.png)", "n")
  eq(api.nvim_buf_get_lines(buf, 0, 1, false)[1], "あい![x](x.png)う")
  api.nvim_win_set_cursor(win, { 1, #"あ" })
  picker.insert(buf, win, "!", "i")
  vim.cmd "stopinsert"
  eq(api.nvim_buf_get_lines(buf, 0, 1, false)[1], "あ!い![x](x.png)う")
  api.nvim_win_set_cursor(win, { 2, 0 })
  picker.insert(buf, win, "![y](y.png)", "n")
  eq(api.nvim_buf_get_lines(buf, 1, 2, false)[1], "![y](y.png)")
end)

test("プレビューは 1 枚だけ置く（速く動かしたら最後の 1 枚だけ描き、前の配置は消す）", function()
  local out = {}
  image._writer = function(d)
    out[#out + 1] = d
  end
  image._set_kitty(true)
  picker._reset()
  local dir = vim.fn.tempname()
  local files = {}
  for i = 1, 4 do
    files[i] = dir .. "/p" .. i .. ".png"
    write_png(files[i], 100, 50)
  end
  vim.cmd "silent! only | enew!"
  local pbuf = api.nvim_create_buf(false, true)
  local pwin = api.nvim_open_win(pbuf, false, { relative = "editor", row = 1, col = 1, width = 40, height = 20, border = "rounded" })
  local pv = picker.new_preview()
  local drawn = {}
  pv.on_drawn = function(t)
    drawn[#drawn + 1] = t.png
  end
  for i = 1, 3 do
    pv:show(files[i], pwin, pbuf)
  end
  T.wait(1000, function()
    return #drawn > 0
  end)
  vim.wait(100)
  eq(drawn, { files[3] }, "最後の 1 枚だけ描く")
  local s = table.concat(out)
  local _, puts = s:gsub("a=p,", "")
  eq(puts, 1)
  ok(not s:find(vim.base64.encode(files[1]), 1, true), "途中の画像を送った")
  -- 次に移ると前の配置を消し、置いているのは 1 枚
  out = {}
  pv:show(files[4], pwin, pbuf)
  T.wait(1000, function()
    return #drawn > 1
  end)
  s = table.concat(out)
  ok(s:find("a=d,d=i,i=" .. "%d+" .. ",p=1") or s:find("a=d,d=i", 1, true), "前の 1 枚を消していない: " .. s)
  local _, puts2 = s:gsub("a=p,", "")
  eq(puts2, 1)
  -- 枠のある浮き窓の中に置く（枠の分ずらす）: 窓の中身は (row 2, col 2) から
  local cup = s:match "\27%[(%d+;%d+)H\27_Ga=p"
  local info = vim.fn.getwininfo(pwin)[1]
  eq(cup, (info.winrow + 2 + 1) .. ";" .. (info.wincol + 1))
  pv:close()
  ok(table.concat(out):find("a=d,d=i", 1, true))
  api.nvim_win_close(pwin, true)
  image._set_kitty(false)
end)

local lazy = vim.fn.expand "~/.local/share/nvim/lazy"
local has_telescope = vim.fn.isdirectory(lazy .. "/telescope.nvim") == 1 and vim.fn.isdirectory(lazy .. "/plenary.nvim") == 1

test("telescope: 一覧を開き、選ぶと md に入る", function()
  if not has_telescope then T.skip "telescope が無い" end
  vim.opt.rtp:append(lazy .. "/plenary.nvim")
  vim.opt.rtp:append(lazy .. "/telescope.nvim")
  image._set_kitty(false)
  local root = make_repo()
  vim.cmd("silent! only | edit " .. vim.fn.fnameescape(root .. "/qiita/public/post.md"))
  local buf, win = api.nvim_get_current_buf(), api.nvim_get_current_win()
  api.nvim_buf_set_lines(buf, 0, -1, false, { "" })
  local kind = picker.pick { mode = "n" }
  eq(kind, "telescope")
  -- 絞り込んで選ぶ
  T.wait(500, function()
    return vim.bo.filetype == "TelescopePrompt"
  end)
  eq(vim.bo.filetype, "TelescopePrompt")
  -- 既定は通常モードで開く（j/k ですぐ選べる）
  T.wait(500, function()
    return vim.fn.mode() == "n"
  end)
  eq(vim.fn.mode(), "n")
  -- i で絞り込みの入力へ
  api.nvim_feedkeys("ia.png", "xt", false)
  vim.wait(300)
  api.nvim_feedkeys(vim.keycode "<CR>", "xt", false)
  T.wait(1000, function()
    return api.nvim_buf_get_lines(buf, 0, 1, false)[1] ~= ""
  end)
  eq(api.nvim_buf_get_lines(buf, 0, 1, false)[1], "![a](../../images/a.png)")
  eq(api.nvim_get_current_win(), win)
  vim.cmd "stopinsert"
end)

test("telescope が無ければ vim.ui.select に落ちる", function()
  local root = make_repo()
  vim.cmd("silent! only | edit " .. vim.fn.fnameescape(root .. "/qiita/public/post.md"))
  local buf = api.nvim_get_current_buf()
  api.nvim_buf_set_lines(buf, 0, -1, false, { "" })
  local orig = vim.ui.select
  local items
  vim.ui.select = function(list, o, cb)
    items = vim.tbl_map(o.format_item, list)
    cb(list[4])
  end
  local kind = picker.pick { mode = "n", no_telescope = true }
  vim.ui.select = orig
  eq(kind, "select")
  eq(items, { "images/a.png", "images/b.JPG", "new.webp", "qiita/public/anim.gif" })
  eq(api.nvim_buf_get_lines(buf, 0, 1, false)[1], "![anim](anim.gif)")
end)
