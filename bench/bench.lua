-- 更新 1 回の時間を測る。README の決定表（idle / debounce の既定値）の根拠。
--   make bench [ARTICLE=path] [BUDOUX=budoux.lua の場所]
-- 横並び（プレビュー幅 ≒ 100 桁）で、次を測る:
--   cold … 覚えた結果を全部捨てて組む（初めて開いた時・幅が変わった時）
--   edit … 1 段落だけ 1 文字変えて組む（打鍵の後の普通の更新）
--   place … 画像の置き直し（端末への書き出しは捨てる）
-- 画像の初回取得（変換・コマ分け）は測る前に済ませておく（目標の対象外）。

local root = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h")
vim.opt.rtp:prepend(root)
local budoux_dir = vim.env.BUDOUX
if budoux_dir and budoux_dir ~= "" then vim.opt.rtp:prepend(vim.fn.expand(budoux_dir)) end

local article = _G.arg[1]
if not article or article == "" then article = root .. "/README.md" end
local assets = vim.fn.stdpath "cache" .. "/mdview/bench"

vim.o.columns = 200
vim.o.lines = 50

local image = require "mdview.image"
local wrap = require "mdview.wrap"
local render = require "mdview.render"
local view = require "mdview.view"
local media = require "mdview.media"
require("mdview").setup { heading = { image = vim.env.HEADING ~= "text" } }

local budoux_mode = "なし（禁則のみ）"
if budoux_dir and budoux_dir ~= "" then
  budoux_mode = "budoux.lua（" .. budoux_dir .. "）"
elseif vim.env.BUDOUX_PROXY == "1" then
  -- budoux.lua を動かさずに、同じ量の仕事（1 文字ごとに 16 回の表引きと 2〜3 文字の連結）をする代役。
  -- 推測の材料であって実測ではない。
  local model = {}
  for _, k in ipairs { "UW1", "UW2", "UW3", "UW4", "UW5", "UW6", "BW1", "BW2", "BW3", "TW1", "TW2", "TW3", "TW4" } do
    model[k] = {}
  end
  wrap._set_parser {
    parse = function(_, text)
      local chars = {}
      for c in text:gmatch "[%z\1-\127\194-\244][\128-\191]*" do
        chars[#chars + 1] = c
      end
      local chunks, start, score = {}, 1, 0
      local m = model
      for i = 2, #chars do
        local p1, p2, p3 = chars[i - 3] or "", chars[i - 2] or "", chars[i - 1]
        local w1, w2, w3 = chars[i], chars[i + 1] or "", chars[i + 2] or ""
        score = (m.UW1[p1] or 0) + (m.UW2[p2] or 0) + (m.UW3[p3] or 0) + (m.UW4[w1] or 0) + (m.UW5[w2] or 0) + (m.UW6[w3] or 0)
        score = score + (m.BW1[p2 .. p3] or 0) + (m.BW2[p3 .. w1] or 0) + (m.BW3[w1 .. w2] or 0)
        score = score + (m.TW1[p1 .. p2 .. p3] or 0) + (m.TW2[p2 .. p3 .. w1] or 0) + (m.TW3[p3 .. w1 .. w2] or 0) + (m.TW4[w1 .. w2 .. w3] or 0)
        if i % 3 == 0 and score == 0 then
          chunks[#chunks + 1] = table.concat(chars, "", start, i - 1)
          start = i
        end
      end
      chunks[#chunks + 1] = table.concat(chars, "", start, #chars)
      return chunks
    end,
  }
  budoux_mode = "代役（budoux と同じ量の表引き。推測）"
else
  wrap._set_parser(false)
end

-- 画像は端末が無いので、書き出しを捨てて Kitty 対応として動かす
image._set_kitty(true)
image._writer = function() end

local src = vim.fn.readfile(article)
local imgs = {
  "![写真](" .. assets .. "/img_1200x800.png)",
  "![jpeg](" .. assets .. "/photo.jpg)",
  "![gif](" .. assets .. "/anim.gif)",
  "![動画](" .. assets .. "/clip.mp4)",
}

local function with_images(lines)
  local out = vim.deepcopy(lines)
  -- 記事の 1/5 ごとに 1 枚ずつ挟む
  for i, im in ipairs(imgs) do
    local at = math.floor(#out * i / 5)
    table.insert(out, at, "")
    table.insert(out, at + 1, im)
    table.insert(out, at + 2, "")
  end
  -- コード（treesitter）と表も 1 つずつ足す
  local extra = {
    "",
    "```lua:init.lua",
    "local M = {}",
    "function M.setup(opts)",
    "  opts = opts or {}",
    "  for k, v in pairs(opts) do",
    "    print(k, v)",
    "  end",
    "  return M",
    "end",
    "return M",
    "```",
    "",
    "| 日 | 距離 | 宿 |",
    "|:--|--:|:--|",
    "| 8/12 | 92km | **千歳** |",
    "| 8/13 | 120km | `苫小牧` |",
    "| 8/14 | 88km | [室蘭](https://example.com) |",
    "",
  }
  vim.list_extend(out, extra)
  return out
end

local function times10(lines)
  local out = {}
  for r = 1, 10 do
    for i, l in ipairs(lines) do
      -- front matter は最初の 1 回だけ
      -- 同じブロックの使い回しで速く見えないよう、2 回目以降は各行の末尾に印を足して別物にする
      if r == 1 then
        out[#out + 1] = l
      elseif i > 15 then
        local plain = l:match "%S" and not l:match "^%s*[|`<]" and not l:match "^%-%-%-"
        out[#out + 1] = plain and (l .. " " .. r) or l
      end
    end
  end
  return out
end

local function stats(xs)
  table.sort(xs)
  local n = #xs
  local sum = 0
  for _, x in ipairs(xs) do
    sum = sum + x
  end
  return {
    n = n,
    median = xs[math.ceil(n / 2)],
    p95 = xs[math.ceil(n * 0.95)],
    max = xs[n],
    mean = sum / n,
  }
end

local function clear_caches()
  render.new_generation()
  render.new_generation()
end

local function run(name, lines, iterations)
  vim.cmd "silent! only | enew!"
  local buf = vim.api.nvim_get_current_buf()
  vim.api.nvim_buf_set_name(buf, root .. "/bench/qiita/public/" .. name .. ".md")
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  view.split() -- 横並び
  local st = view.get(buf)
  -- 画像の初回取得を済ませる（目標の対象外）
  vim.wait(60000, function()
    if require("mdview.heading").busy() then return false end
    for _, im in ipairs(st.doc.images) do
      local e = media.get(im.key)
      if not e or e.state == "loading" then return false end
    end
    local loading = false
    for _, l in ipairs(st.doc.lines) do
      if l:find("読み込み中", 1, true) then loading = true end
    end
    return not loading
  end, 20)
  view.update(st, true)

  -- 書き換える段落（本文の中ほどの、空でない行）
  local target
  for i = math.floor(#lines / 2), #lines do
    if lines[i]:match "[^%s]" and not lines[i]:match "^[#!|`<-]" then
      target = i
      break
    end
  end

  local cold, edit, place, layout_only, apply_only = {}, {}, {}, {}, {}
  for k = 1, iterations do
    clear_caches()
    local t0 = vim.uv.hrtime()
    view.update(st, true)
    cold[#cold + 1] = (vim.uv.hrtime() - t0) / 1e6

    local l = vim.api.nvim_buf_get_lines(buf, target - 1, target, false)[1]
    vim.api.nvim_buf_set_lines(buf, target - 1, target, false, { l .. (k % 2 == 0 and "あ" or "い") })
    t0 = vim.uv.hrtime()
    view.update(st)
    edit[#edit + 1] = (vim.uv.hrtime() - t0) / 1e6

    -- 内訳: 組むだけ / 書くだけ
    vim.api.nvim_buf_set_lines(buf, target - 1, target, false, { l .. "う" })
    local all = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
    t0 = vim.uv.hrtime()
    render.new_generation()
    local doc = render.layout(all, {
      width = st.width,
      soft_break = "newline",
      budoux = true,
      max_rows = 20,
      resolve = function(s)
        return media.resolve(s, "/")
      end,
    })
    layout_only[#layout_only + 1] = (vim.uv.hrtime() - t0) / 1e6
    t0 = vim.uv.hrtime()
    view.apply(st.prev, doc)
    apply_only[#apply_only + 1] = (vim.uv.hrtime() - t0) / 1e6

    t0 = vim.uv.hrtime()
    st.placer:place(st.prev_win, st.doc.images)
    place[#place + 1] = (vim.uv.hrtime() - t0) / 1e6
  end
  local result = {
    name = name,
    lines = #lines,
    preview_lines = #st.doc.lines,
    images = #st.doc.images,
    heading_images = (function()
      local n = 0
      for _, im in ipairs(st.doc.images) do
        if im.key and im.key:find("^heading:") then n = n + 1 end
      end
      return n
    end)(),
    width = st.width,
    cold = stats(cold),
    edit = stats(edit),
    layout_edit = stats(layout_only),
    apply = stats(apply_only),
    place = stats(place),
  }
  view.split()
  return result
end

-- 1 回目の require・treesitter の読み込みなどを除くための空回し
run("warmup", with_images(src), 3)

local results = {
  heading = require("mdview.config").options.heading.image and "画像" or "文字",
  budoux = budoux_mode,
  nvim = tostring(vim.version()),
  runs = {
    run("article", src, 50),
    run("article+images", with_images(src), 50),
    run("article x10+images", with_images(times10(src)), 20),
  },
}
local out = vim.env.BENCH_OUT
if out and out ~= "" then vim.fn.writefile({ vim.json.encode(results) }, out) end
local function fmt(s)
  return string.format("median %.2f / p95 %.2f / max %.2f ms", s.median, s.p95, s.max)
end
io.write("budoux: ", budoux_mode, " / 見出し: ", results.heading, "\n")
for _, r in ipairs(results.runs) do
  io.write(string.format("\n[%s] 元 %d 行 → 表示 %d 行, 画像 %d（うち見出し %d）, 幅 %d\n", r.name, r.lines, r.preview_lines, r.images, r.heading_images, r.width))
  io.write("  cold  : ", fmt(r.cold), "\n")
  io.write("  edit  : ", fmt(r.edit), "\n")
  io.write("   内訳 layout: ", fmt(r.layout_edit), "\n")
  io.write("   内訳 apply : ", fmt(r.apply), "\n")
  io.write("  place : ", fmt(r.place), "\n")
end
os.exit(0)
