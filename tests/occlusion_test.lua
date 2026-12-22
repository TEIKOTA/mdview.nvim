local media = require "mdview.media"
local image = require "mdview.image"
local picker = require "mdview.picker"
local config = require "mdview.config"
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

local out
local function capture()
  out = {}
  image._writer = function(d)
    out[#out + 1] = d
  end
end
local function sent()
  return table.concat(out)
end

--- 窓の上の方に画像 A（行 0〜3）、下の方に画像 B（行 20〜23）を置いた状態を作る
local function setup()
  vim.o.columns, vim.o.lines = 120, 40
  config.setup {}
  image._set_kitty(true)
  media._reset()
  vim.cmd "silent! only | enew!"
  local buf = api.nvim_get_current_buf()
  local lines = {}
  for i = 1, 60 do
    lines[i] = ""
  end
  api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  local win = api.nvim_get_current_win()
  local ea, eb
  local pa, pb = vim.fn.tempname() .. ".png", vim.fn.tempname() .. ".png"
  write_png(pa, 80, 64)
  write_png(pb, 80, 64)
  ea = media.resolve(pa, nil, function() end)
  eb = media.resolve(pb, nil, function() end)
  T.wait(500, function()
    return ea.state ~= "loading" and eb.state ~= "loading"
  end)
  local placer = media.new_placer()
  local images = {
    { row = 0, col = 0, rows = 4, cols = 10, key = ea.key },
    { row = 20, col = 0, rows = 4, cols = 10, key = eb.key },
  }
  capture()
  placer:place(win, images)
  return placer, ea, eb, win
end

local function wait_refresh()
  vim.wait(media.REFRESH_MS + 80)
end

test("浮き窓が重なった画像だけ隠し、閉じたら a=p で戻す（再送しない・重ならない画像は触らない）", function()
  local placer, ea, eb = setup()
  ok(sent():find("a=p,i=" .. ea.id, 1, true) and sent():find("a=p,i=" .. eb.id, 1, true), "初めは両方置く")
  capture()
  -- A（画面の 1〜4 行目）にだけ重なる浮き窓（枠つき）
  local fbuf = api.nvim_create_buf(false, true)
  local fwin = api.nvim_open_win(fbuf, false, { relative = "editor", row = 1, col = 3, width = 20, height = 3, border = "rounded" })
  wait_refresh()
  local s = sent()
  ok(s:find("a=d,d=i,i=" .. ea.id .. ",p=" .. (placer.pid_base + 1), 1, true), "重なった A を消していない: " .. s)
  ok(not s:find("i=" .. eb.id, 1, true), "重ならない B に触った: " .. s)
  ok(not s:find("d=I", 1, true) and not s:find("d=A", 1, true), "画像のデータまで消した")
  capture()
  api.nvim_win_close(fwin, true)
  wait_refresh()
  s = sent()
  ok(s:find("a=p,i=" .. ea.id .. ",p=" .. (placer.pid_base + 1), 1, true), "閉じた後に A を戻していない: " .. s)
  ok(not s:find("a=t", 1, true), "再送した: " .. s)
  ok(not s:find("i=" .. eb.id, 1, true), "B に触った: " .. s)
  placer:forget()
  image._set_kitty(false)
end)

test("浮き窓が動いて重ならなくなったら戻し、別の画像に重なればそちらを隠す", function()
  local placer, ea, eb = setup()
  local fbuf = api.nvim_create_buf(false, true)
  local fwin = api.nvim_open_win(fbuf, false, { relative = "editor", row = 1, col = 3, width = 20, height = 3 })
  wait_refresh()
  capture()
  api.nvim_win_set_config(fwin, { relative = "editor", row = 21, col = 3 })
  vim.api.nvim_exec_autocmds("WinResized", {}) -- 位置だけの変更では窓の autocmd が出ないことがある
  wait_refresh()
  local s = sent()
  ok(s:find("a=p,i=" .. ea.id, 1, true), "A を戻していない: " .. s)
  ok(s:find("a=d,d=i,i=" .. eb.id, 1, true), "B を隠していない: " .. s)
  api.nvim_win_close(fwin, true)
  placer:forget()
  image._set_kitty(false)
end)

test("浮き窓の枠だけが重なる時も隠す（下の枠）", function()
  local placer, ea, eb = setup()
  capture()
  -- B は画面の 21〜24 行目。外の角を 17 行目・中身 3 行にすると、中身は 18〜20 行目で、下の枠（21 行目）だけが B に重なる
  local fbuf = api.nvim_create_buf(false, true)
  local fwin = api.nvim_open_win(fbuf, false, { relative = "editor", row = 16, col = 3, width = 20, height = 3, border = "single" })
  eq(vim.fn.getwininfo(fwin)[1].winrow, 17)
  wait_refresh()
  ok(sent():find("a=d,d=i,i=" .. eb.id, 1, true), "枠の重なりで隠していない: " .. sent())
  ok(not sent():find("i=" .. ea.id, 1, true), "A に触った")
  api.nvim_win_close(fwin, true)
  placer:forget()
  image._set_kitty(false)
end)

test("矩形の重なりの判定（1 マスでも重なれば重なる）", function()
  local a = { row = 1, col = 1, rows = 4, cols = 10 }
  eq(media.overlaps(a, { row = 4, col = 10, rows = 1, cols = 1 }), true)
  eq(media.overlaps(a, { row = 5, col = 1, rows = 3, cols = 3 }), false)
  eq(media.overlaps(a, { row = 1, col = 11, rows = 3, cols = 3 }), false)
end)

local lazy = vim.fn.expand "~/.local/share/nvim/lazy"
local has_telescope = vim.fn.isdirectory(lazy .. "/telescope.nvim") == 1 and vim.fn.isdirectory(lazy .. "/plenary.nvim") == 1

test("picker を開いている間はプレビュー側の画像を全部隠し、picker のプレビュー画像は出し、閉じたら戻す", function()
  if not has_telescope then T.skip "telescope が無い" end
  vim.opt.rtp:append(lazy .. "/plenary.nvim")
  vim.opt.rtp:append(lazy .. "/telescope.nvim")
  local placer, ea, eb = setup()
  -- 候補になる画像の入った repo（git の外の場所でも md のフォルダ以下を探す）
  local dir = vim.fn.tempname()
  write_png(dir .. "/pick-me.png", 100, 50)
  vim.fn.writefile({ "" }, dir .. "/post.md")
  vim.cmd "vsplit"
  vim.cmd("edit " .. vim.fn.fnameescape(dir .. "/post.md"))
  capture()
  local drawn
  picker.pick {
    mode = "n",
    on_preview = function(pv)
      pv.on_drawn = function()
        drawn = true
      end
    end,
  }
  T.wait(1500, function()
    return drawn
  end)
  local s = sent()
  ok(media.is_suspended(), "picker を開いても隠していない")
  ok(s:find("a=d,d=i,i=" .. ea.id, 1, true) and s:find("a=d,d=i,i=" .. eb.id, 1, true), "プレビュー側を全部隠していない: " .. s)
  ok(drawn, "picker のプレビュー画像を描いていない")
  ok(not s:find("a=p,i=" .. ea.id, 1, true), "隠した画像を置いた")
  capture()
  api.nvim_feedkeys(vim.keycode "<Esc>", "xt", false)
  T.wait(1000, function()
    return not media.is_suspended()
  end)
  wait_refresh()
  s = sent()
  eq(media.is_suspended(), false, "閉じても戻していない")
  ok(s:find("a=p,i=" .. ea.id, 1, true) and s:find("a=p,i=" .. eb.id, 1, true), "閉じた後に戻していない: " .. s)
  ok(not s:find("a=t,f=100,t=f,i=" .. ea.id, 1, true), "再送した")
  placer:forget()
  vim.cmd "stopinsert"
  image._set_kitty(false)
end)
