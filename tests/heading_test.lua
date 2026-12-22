local heading = require "mdview.heading"
local image = require "mdview.image"
local media = require "mdview.media"
local render = require "mdview.render"
local view = require "mdview.view"
local config = require "mdview.config"
local test, eq, ok = T.test, T.eq, T.ok
local api = vim.api

require("mdview.wrap")._set_parser(false)

local function write_png(path, w, h)
  local function be32(n)
    return string.char(bit.band(bit.rshift(n, 24), 255), bit.band(bit.rshift(n, 16), 255), bit.band(bit.rshift(n, 8), 255), bit.band(n, 255))
  end
  local f = assert(io.open(path, "wb"))
  f:write("\137PNG\r\n\26\n" .. be32(13) .. "IHDR" .. be32(w) .. be32(h) .. string.rep("\0", 8))
  f:close()
end

--- 描く道具の代わり: 頼まれた大きさの PNG の頭だけを書く。calls に頼まれた件数を残す
local calls
local real_runner = heading._runner
local function fake_runner()
  calls = {}
  heading._runner = function(jobs, cb)
    calls[#calls + 1] = #jobs
    local res = {}
    for _, j in ipairs(jobs) do
      write_png(j.out, j.spec.cols * j.spec.cell.w, j.spec.rows * j.spec.cell.h)
      res[j.out] = true
    end
    vim.schedule(function()
      cb(res)
    end)
  end
end

local function setup(kitty)
  config.setup { image = { cell_size = { w = 10, h = 20 } }, heading = { font = "JetBrains Mono" } }
  image._set_kitty(kitty)
  heading._reset()
  heading._dir = vim.fn.tempname()
  media._reset()
  fake_runner()
end

local function layout(src, use)
  render.new_generation()
  return render.layout(vim.split(src, "\n"), {
    width = 40,
    soft_break = "newline",
    budoux = false,
    heading = use and heading.request or nil,
    heading_scale = use and heading.scale or nil,
    heading_generation = heading.generation(),
  })
end

test("段 → 倍率と行数（h1 2.0 倍で 2 行、h4 以下は文字のまま）", function()
  config.setup {}
  eq({ heading.scale(1), heading.rows(1) }, { 2.0, 2 })
  eq({ heading.scale(2), heading.rows(2) }, { 1.6, 2 })
  eq({ heading.scale(3), heading.rows(3) }, { 1.3, 2 })
  eq({ heading.scale(4), heading.rows(4) }, { nil, nil })
  config.setup { heading = { scale = { 3.0, 1.0 } } }
  eq({ heading.scale(1), heading.rows(1) }, { 3.0, 3 })
  eq(heading.scale(2), nil, "1 倍は画像にしない")
  config.setup {}
end)

test("キャッシュの鍵: 文字・段・字の族・色・1 マスの画素数・幅のどれが変わっても変わる", function()
  local base = { text = "見出し", scale = 2, font = "JetBrains Mono", fallback = "Hiragino Sans", color = "7E9CD8", cell = { w = 10, h = 20 }, cols = 12, rows = 2 }
  local k = heading.key(base)
  eq(heading.key(vim.deepcopy(base)), k, "同じなら同じ鍵")
  for field, v in pairs { text = "見出し2", scale = 1.6, font = "Menlo", fallback = "Osaka", color = "FFFFFF", cols = 13, rows = 3 } do
    local s = vim.deepcopy(base)
    s[field] = v
    ok(heading.key(s) ~= k, field .. " が鍵に入っていない")
  end
  local s = vim.deepcopy(base)
  s.cell = { w = 11, h = 20 }
  ok(heading.key(s) ~= k, "1 マスの画素数が鍵に入っていない")
end)

test("描けるまでは色と太字の文字で出し、描けたら画像の行に差し替える", function()
  setup(true)
  local doc = layout("# 見出し\n\n本文", true)
  eq(doc.lines[1], "見出し", "描けるまでは文字")
  eq(doc.images, {})
  T.wait(1000, function()
    return #calls > 0 and heading.generation() > 0
  end)
  doc = layout("# 見出し\n\n本文", true)
  -- 「見出し」は 6 桁 × 2.0 倍 = 12 桁、h1 は 2 行。下線は画像の幅
  eq(doc.lines, { "", "", string.rep("━", 12), "", "本文" })
  eq(#doc.images, 1)
  eq({ doc.images[1].row, doc.images[1].rows, doc.images[1].cols }, { 0, 2, 12 })
  ok(media.get(doc.images[1].key).state == "ready", "置く係から引ける")
  image._set_kitty(false)
end)

test("同じ見出しは描き直さない（まとめて 1 回で描き、2 回目はキャッシュ）", function()
  setup(true)
  layout("# A\n\n## B\n\n### C", true)
  T.wait(1000, function()
    return #calls > 0
  end)
  eq(calls, { 3 }, "3 つを 1 回の起動で描く")
  layout("# A\n\n## B\n\n### C", true)
  vim.wait(50)
  eq(calls, { 3 }, "2 回目は描かない")
  -- 覚えを捨てても、ディスクのキャッシュがあれば描かない（_dir はそのまま）
  heading._reset()
  fake_runner()
  local doc = layout("# A\n\n## B\n\n### C", true)
  vim.wait(50)
  eq(calls, {})
  eq(#doc.images, 3)
  image._set_kitty(false)
end)

test("長い見出しは幅で折り返し、行ごとに画像にする", function()
  setup(true)
  local text = "とても長い見出しの文字がプレビューの幅を超える"
  layout("# " .. text, true)
  T.wait(1000, function()
    return #calls > 0
  end)
  local doc = layout("# " .. text, true)
  ok(#doc.images >= 2, "折り返していない: " .. #doc.images)
  for i, im in ipairs(doc.images) do
    eq(im.rows, 2)
    ok(im.cols <= 40, "幅を超えた")
    eq(im.row, (i - 1) * 2)
  end
  image._set_kitty(false)
end)

test("画像が使えない時（非対応の端末・無効）は色と太字の文字のまま", function()
  setup(false)
  eq(heading.enabled(), false)
  config.setup { heading = { image = false } }
  image._set_kitty(true)
  eq(heading.enabled(), false)
  image._set_kitty(false)
  config.setup {}
  -- view からの組み立ても文字になる
  vim.cmd "silent! only | enew!"
  local buf = api.nvim_get_current_buf()
  api.nvim_buf_set_lines(buf, 0, -1, false, { "# 見出し", "", "本文" })
  view.split()
  local st = view.get(buf)
  eq(api.nvim_buf_get_lines(st.prev, 0, 1, false), { "見出し" })
  local hl
  for _, m in ipairs(api.nvim_buf_get_extmarks(st.prev, view.ns, { 0, 0 }, { 0, -1 }, { details = true })) do
    hl = m[4].hl_group
  end
  eq(hl, "MdViewH1")
  view.split()
end)

test("色テーマが変わったら新しい色の見出しを頼み直す", function()
  setup(true)
  vim.api.nvim_set_hl(0, "MdViewH1", { fg = 0x112233 })
  layout("# 色", true)
  T.wait(1000, function()
    return #calls > 0
  end)
  local gen = heading.generation()
  vim.api.nvim_set_hl(0, "MdViewH1", { fg = 0x445566 })
  vim.cmd "doautocmd ColorScheme"
  T.wait(500, function()
    return heading.generation() > gen
  end)
  ok(heading.generation() > gen, "ColorScheme で組み直しを頼んでいない")
  layout("# 色", true)
  T.wait(1000, function()
    return #calls > 1
  end)
  eq(#calls, 2, "新しい色で描き直していない")
  vim.api.nvim_set_hl(0, "MdViewH1", { link = "@markup.heading.1" })
  image._set_kitty(false)
end)

test("OSC 66（文字の大きさを変える）は送らない", function()
  setup(true)
  local out = {}
  image._writer = function(d)
    out[#out + 1] = d
  end
  vim.cmd "silent! only | enew!"
  local buf = api.nvim_get_current_buf()
  api.nvim_buf_set_name(buf, vim.fn.tempname() .. ".md")
  api.nvim_buf_set_lines(buf, 0, -1, false, { "# 見出し", "", "## 次", "", "本文" })
  view.split()
  local st = view.get(buf)
  T.wait(1000, function()
    return st.doc and #st.doc.images == 2
  end)
  eq(#st.doc.images, 2, "見出しが画像になっていない")
  -- 置くのは vim.schedule の後
  T.wait(500, function()
    return table.concat(out):find("a=p", 1, true) ~= nil
  end)
  local s = table.concat(out)
  ok(s:find("a=p", 1, true), "見出しの画像を置いていない")
  ok(not s:find("\27]66", 1, true), "OSC 66 を送った")
  view.split()
  image._set_kitty(false)
end)

test("本物の道具（swift）で日本語と英字の見出しを描ける", function()
  if vim.fn.executable "swiftc" ~= 1 then T.skip "swiftc が無い" end
  heading._runner = real_runner
  config.setup { image = { cell_size = { w = 10, h = 20 } } }
  image._set_kitty(true)
  heading._reset()
  heading._dir = vim.fn.tempname()
  local t0 = vim.uv.hrtime()
  local e = heading.request(1, "見出し Heading", 28, 2)
  T.wait(60000, function()
    return e.state ~= "loading"
  end)
  eq(e.state, "ready")
  eq({ e.w, e.h }, { 280, 40 })
  io.write(string.format("     （本物の道具で 1 件: %.0f ms。ビルド済みでなければビルド込み）\n", (vim.uv.hrtime() - t0) / 1e6))
  image._set_kitty(false)
end)
