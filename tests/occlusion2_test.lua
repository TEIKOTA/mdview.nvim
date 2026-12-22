-- 独立レビューで見つかった流れのテスト（古い場所への置き直し・止めたままになる・picker の画像の残り・
-- placement id の衝突・イベントの出ない浮き窓の移動・すぐ隠す・送る順）
local media = require "mdview.media"
local image = require "mdview.image"
local picker = require "mdview.picker"
local config = require "mdview.config"
local view = require "mdview.view"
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

local out = {}
local function capture()
  out = {}
  image._writer = function(d)
    out[#out + 1] = d
  end
end
local function sent()
  return table.concat(out)
end

--- 画像の入った md を横並びで開く
local function open_md()
  vim.o.columns, vim.o.lines = 120, 40
  config.setup { heading = { image = false } }
  image._set_kitty(true)
  require("mdview.wrap")._set_parser(false)
  vim.cmd "silent! only | enew!"
  local dir = vim.fn.tempname()
  write_png(dir .. "/a.png", 80, 64)
  vim.fn.writefile({ "本文", "", "![a](a.png)", "", "text" }, dir .. "/post.md")
  vim.cmd("edit " .. vim.fn.fnameescape(dir .. "/post.md"))
  local buf = api.nvim_get_current_buf()
  capture()
  view.split()
  local st = view.get(buf)
  T.wait(1000, function()
    return next(st.placer.placed) ~= nil
  end)
  ok(next(st.placer.placed) ~= nil, "画像を置いていない")
  return st, buf
end

local function float_open_close()
  local fw = api.nvim_open_win(api.nvim_create_buf(false, true), false, { relative = "editor", row = 30, col = 80, width = 10, height = 2 })
  vim.wait(150)
  api.nvim_win_close(fw, true)
  vim.wait(150)
end

local function finish(st)
  if st.state ~= "source" then view.set_state(st, "source") end
  vim.wait(50)
  image._set_kitty(false)
  config.setup {}
end

test("md だけに戻した後は、浮き窓が出入りしても古い画像を置き直さない", function()
  local st = open_md()
  view.preview() -- split → preview
  vim.wait(200)
  view.preview() -- source
  vim.wait(100)
  eq(st.state, "source")
  eq(st.placer.win, nil, "置く場所を覚えたまま（浮き窓の出入りで置き直しうる）")
  capture()
  float_open_close()
  ok(not sent():find("a=p", 1, true), "md の上に画像を置いた: " .. sent())
  finish(st)
end)

test("プレビューの窓に別の buffer を開いたら、浮き窓が出入りしても置かない", function()
  local st = open_md()
  api.nvim_set_current_win(st.prev_win)
  capture()
  vim.cmd "enew"
  vim.wait(150)
  ok(sent():find("a=d", 1, true), "置いていた画像を消していない")
  eq(st.placer.placed, {}, "別の buffer の上に置き直した: " .. sent())
  capture()
  float_open_close()
  ok(not sent():find("a=p", 1, true), "別の buffer の上に置いた: " .. sent())
  vim.cmd "silent! only"
  finish(st)
end)

test("picker が途中で error になっても、止めたままにならない", function()
  local st = open_md()
  local saved = {}
  local names = { "telescope.pickers", "telescope.finders", "telescope.config", "telescope.actions", "telescope.actions.state", "telescope.previewers" }
  for _, n in ipairs(names) do
    saved[n] = package.loaded[n]
  end
  package.loaded["telescope.pickers"] = {
    new = function()
      error "boom"
    end,
  }
  package.loaded["telescope.finders"] = { new_table = function() end }
  package.loaded["telescope.config"] = { values = { generic_sorter = function() end } }
  package.loaded["telescope.actions"] = {}
  package.loaded["telescope.actions.state"] = {}
  package.loaded["telescope.previewers"] = {
    Previewer = {
      new = function()
        return {}
      end,
    },
  }
  local okp = pcall(picker.pick, { mode = "n", buf = st.src, win = st.src_win })
  for _, n in ipairs(names) do
    package.loaded[n] = saved[n]
  end
  eq(okp, false)
  eq(media.is_suspended(), false, "止めたまま")
  capture()
  view.update(st, true)
  vim.wait(100)
  ok(sent():find("a=p", 1, true), "置き直していない: " .. sent())
  finish(st)
end)

test("picker のプレビュー欄の窓が消えたら（端末を狭めた時など）、置いていた 1 枚を消す", function()
  image._set_kitty(true)
  picker._reset()
  local p = vim.fn.tempname() .. ".png"
  write_png(p, 100, 50)
  local pbuf = api.nvim_create_buf(false, true)
  local pwin = api.nvim_open_win(pbuf, false, { relative = "editor", row = 1, col = 1, width = 40, height = 20 })
  local pv = picker.new_preview()
  local drawn
  pv.on_drawn = function()
    drawn = true
  end
  capture()
  pv:show(p, pwin, pbuf)
  T.wait(1000, function()
    return drawn
  end)
  ok(sent():find("a=p", 1, true))
  capture()
  api.nvim_win_close(pwin, true) -- teardown は呼ばれない
  vim.wait(100)
  ok(sent():find("a=d,d=i", 1, true), "残った: " .. sent())
  pv:close()
  image._set_kitty(false)
end)

test("同じ画像を 2 つの置く係で出しても placement id が衝突しない", function()
  image._set_kitty(true)
  config.setup {}
  vim.cmd "silent! only | enew!"
  local lines = {}
  for i = 1, 40 do
    lines[i] = ""
  end
  api.nvim_buf_set_lines(0, 0, -1, false, lines)
  vim.cmd "vsplit"
  local w1 = api.nvim_get_current_win()
  local w2 = vim.fn.win_getid(vim.fn.winnr "l" == vim.fn.winnr() and vim.fn.winnr "h" or vim.fn.winnr "l")
  local p = vim.fn.tempname() .. ".png"
  write_png(p, 80, 64)
  local e = media.resolve(p, nil, function() end)
  T.wait(500, function()
    return e.state ~= "loading"
  end)
  local images = { { row = 0, col = 0, rows = 4, cols = 10, key = e.key } }
  local a, b = media.new_placer(), media.new_placer()
  a:place(w1, images)
  b:place(w2, images)
  local ka, kb = next(a.placed), next(b.placed)
  ok(ka ~= kb, "同じ (i, p) を使った: " .. tostring(ka))
  capture()
  a:forget()
  ok(not sent():find("p=" .. (b.pid_base + 1), 1, true), "もう一方の置き場所を消した")
  b:forget()
  vim.cmd "silent! only"
  image._set_kitty(false)
end)

local function two_images()
  vim.o.columns, vim.o.lines = 120, 40
  config.setup {}
  image._set_kitty(true)
  vim.cmd "silent! only | enew!"
  local lines = {}
  for i = 1, 60 do
    lines[i] = ""
  end
  api.nvim_buf_set_lines(0, 0, -1, false, lines)
  local win = api.nvim_get_current_win()
  local ps = { vim.fn.tempname() .. ".png", vim.fn.tempname() .. ".png" }
  local es = {}
  for i, p in ipairs(ps) do
    write_png(p, 80, 64)
    es[i] = media.resolve(p, nil, function() end)
  end
  T.wait(500, function()
    return es[1].state ~= "loading" and es[2].state ~= "loading"
  end)
  local placer = media.new_placer()
  local images = {
    { row = 0, col = 0, rows = 4, cols = 10, key = es[1].key },
    { row = 20, col = 0, rows = 4, cols = 10, key = es[2].key },
  }
  placer:place(win, images)
  return placer, es[1], es[2], win, images
end

test("イベントの出ない浮き窓の移動・hide の切り替えも拾う（浮き窓がある間だけ確かめる）", function()
  local placer, ea = two_images()
  local fw = api.nvim_open_win(api.nvim_create_buf(false, true), false, { relative = "editor", row = 30, col = 60, width = 10, height = 2 })
  vim.wait(150)
  capture()
  -- 位置だけ変える（autocmd は出ない）
  api.nvim_win_set_config(fw, { relative = "editor", row = 1, col = 2 })
  T.wait(500, function()
    return sent():find("a=d,d=i,i=" .. ea.id, 1, true) ~= nil
  end)
  ok(sent():find("a=d,d=i,i=" .. ea.id, 1, true), "動いて重なったのに隠していない")
  capture()
  api.nvim_win_set_config(fw, { hide = true })
  T.wait(500, function()
    return sent():find("a=p,i=" .. ea.id, 1, true) ~= nil
  end)
  ok(sent():find("a=p,i=" .. ea.id, 1, true), "hide したのに戻していない")
  api.nvim_win_close(fw, true)
  placer:forget()
  image._set_kitty(false)
end)

test("浮き窓が開いたら debounce を待たずに隠す（戻すのは debounce の後）", function()
  local placer, ea = two_images()
  local saved = media.REFRESH_MS
  media.REFRESH_MS = 400
  capture()
  local fw = api.nvim_open_win(api.nvim_create_buf(false, true), false, { relative = "editor", row = 1, col = 2, width = 10, height = 2 })
  vim.wait(40)
  ok(sent():find("a=d,d=i,i=" .. ea.id, 1, true), "すぐ隠していない: " .. sent())
  capture()
  api.nvim_win_close(fw, true)
  vim.wait(40)
  ok(not sent():find("a=p", 1, true), "debounce を待たずに戻した")
  vim.wait(500)
  ok(sent():find("a=p,i=" .. ea.id, 1, true), "戻していない")
  media.REFRESH_MS = saved
  placer:forget()
  image._set_kitty(false)
end)

test("置き直しでは消す（a=d）を置く（a=p）より先に送る", function()
  local placer, ea, eb, win, images = two_images()
  capture()
  -- 1 枚目と 2 枚目の場所を入れ替える（id と p の組が変わる）
  placer:place(win, { images[2], images[1] })
  local s = sent()
  local first_p = s:find("a=p", 1, true)
  local last_d = 0
  for pos in s:gmatch "()a=d" do
    last_d = pos
  end
  ok(first_p and last_d > 0, s)
  ok(last_d < first_p, "a=p の後に a=d を送った: " .. s)
  placer:forget()
  image._set_kitty(false)
  local _ = ea, eb
end)
