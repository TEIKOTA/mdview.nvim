local render = require "mdview.render"
local view = require "mdview.view"
local wrap = require "mdview.wrap"
local test, eq, ok = T.test, T.eq, T.ok

wrap._set_parser(false)

local function layout(src, ctx)
  render.new_generation()
  ctx = vim.tbl_extend("force", { width = 40, soft_break = "newline", budoux = false }, ctx or {})
  return render.layout(vim.split(src, "\n"), ctx)
end

local function marks_of(doc, hl)
  local r = {}
  for _, m in ipairs(doc.marks) do
    if m[4] == hl then r[#r + 1] = { m[1], m[2], m[3] } end
  end
  return r
end

test("見出しは記号を消して色と下線を付ける", function()
  local doc = layout "## はじめに"
  eq(doc.lines, { "はじめに", string.rep("─", 8) })
  eq(marks_of(doc, "MdViewH2"), { { 0, 0, #"はじめに" }, { 1, 0, #string.rep("─", 8) } })
end)

test("太字・リンク・コードの記号を消し、元の文字の位置に色を付ける", function()
  local doc = layout "a **太字** と [リンク](https://x.example) と `code`"
  eq(doc.lines, { "a 太字 と リンク と code" })
  local line = doc.lines[1]
  local s = line:find("太字", 1, true) - 1
  eq(marks_of(doc, "MdViewBold"), { { 0, s, s + #"太字" } })
  local l = line:find("リンク", 1, true) - 1
  eq(marks_of(doc, "MdViewLink"), { { 0, l, l + #"リンク" } })
  local c = line:find("code", 1, true) - 1
  eq(marks_of(doc, "MdViewCodeSpan"), { { 0, c, c + 4 } })
end)

test("取り消し線と斜体、snake_case は斜体にしない", function()
  local doc = layout "~~消す~~ *斜め* snake_case_name"
  eq(doc.lines, { "消す 斜め snake_case_name" })
  eq(#marks_of(doc, "MdViewStrike"), 1)
  eq(#marks_of(doc, "MdViewItalic"), 1)
end)

test("コードブロックは言語名の行と背景、treesitter の色を付ける", function()
  local doc = layout "```lua\nlocal x = 1\n```"
  eq(doc.lines, { "  lua", "  local x = 1" })
  eq(doc.line_hls, { { 0, "MdViewCodeBlock" }, { 1, "MdViewCodeBlock" } })
  local found = false
  for _, m in ipairs(doc.marks) do
    if m[1] == 1 and m[2] == 2 and m[3] == 7 and m[4]:match "^@keyword" then found = true end
  end
  ok(found, "local に @keyword が付く: " .. vim.inspect(doc.marks))
end)

test("Qiita の ```lua:init.lua はファイル名を出す", function()
  local doc = layout "```lua:init.lua\nreturn 1\n```"
  eq(doc.lines[1], "  init.lua")
end)

test("表は罫線で囲み、全角の幅で揃える", function()
  local doc = layout "| 名前 | n |\n|:--|--:|\n| りんご | 12 |\n| a | 3 |"
  eq(doc.lines, {
    "┌────────┬────┐",
    "│ 名前   │  n │",
    "├────────┼────┤",
    "│ りんご │ 12 │",
    "│ a      │  3 │",
    "└────────┴────┘",
  })
  eq(#marks_of(doc, "MdViewTableHead"), 2)
end)

test("箇条書きは深さで印を変え、折り返しは本文の頭に揃える", function()
  local doc = layout("- 一つ目\n  - 二つ目のとても長い項目でございます\n- [x] 済み\n1. 番号", { width = 20 })
  eq(doc.lines, {
    "• 一つ目",
    "  ◦ 二つ目のとても長",
    "    い項目でございま",
    "    す",
    "☑ 済み",
    "1. 番号",
  })
end)

test("引用は左に印を付け、中身は普通に組む", function()
  local doc = layout "> 引用の **文**"
  eq(doc.lines, { "▌ 引用の 文" })
  eq(marks_of(doc, "MdViewQuoteBar"), { { 0, 0, #"▌ " } })
  local s = doc.lines[1]:find("文", 1, true) - 1
  eq(marks_of(doc, "MdViewBold"), { { 0, s, s + #"文" } })
end)

test("front matter は題名とタグだけ、HTML のコメントは出さない", function()
  local doc = layout "---\ntitle: 題名\ntags:\n  - AI\n  - iOS\nprivate: true\n---\n\n<!--\n見えない\n-->\n\n本文"
  eq(doc.lines, { "題名", "#AI #iOS", "", "本文" })
end)

test("段落の改行: newline はそのまま、join は日本語の間を詰め英字の間は空白", function()
  eq(layout("一行目\n二行目").lines, { "一行目", "二行目" })
  eq(layout("一行目\n二行目", { soft_break = "join" }).lines, { "一行目二行目" })
  eq(layout("one\ntwo", { soft_break = "join" }).lines, { "one two" })
  eq(layout("末尾に空白2つ  \n次", { soft_break = "join" }).lines, { "末尾に空白2つ", "次" })
end)

test("画像: 取得済みなら大きさぶんの行を空け、置き場所を返す", function()
  local doc = layout("前\n\n![写真](a.png)\n\n後", {
    resolve = function()
      return { state = "ready", key = "k1", w = 160, h = 64 }
    end,
    cell = { w = 8, h = 16 },
  })
  -- 160x64 px は 8x16 のマスで 20 桁 × 4 行
  eq(doc.lines, { "前", "", "", "", "", "", "", "後" })
  eq(doc.images, { { row = 2, col = 0, rows = 4, cols = 20, src = "a.png", key = "k1" } })
end)

test("画像: 取得中は 1 行の札を出す", function()
  local doc = layout("![写真](https://example.com/a.png)", {
    resolve = function()
      return { state = "loading", key = "k" }
    end,
  })
  eq(doc.lines, { "▣ 読み込み中: 写真" })
  eq(doc.images, {})
end)

test("画像の大きさ: 拡大せず、幅と行の上限に収める", function()
  eq({ render.image_cells(80, 32, 40, 20, { w = 8, h = 16 }) }, { 10, 2 })
  eq({ render.image_cells(3200, 1600, 40, 20, { w = 8, h = 16 }) }, { 40, 10 })
  eq({ render.image_cells(800, 3200, 40, 10, { w = 8, h = 16 }) }, { 5, 10 })
end)

test("元の行 → 表示の行の対応（段落・コード・空行）", function()
  local src = "# 題\n\n本文1\n本文2\n\n```\na\nb\n```"
  local doc = layout(src)
  -- 0:題 1:━ 2:空 3:本文1 4:本文2 5:空 6:a 7:b
  eq(render.row_for_line(doc, 1), 0)
  eq(render.row_for_line(doc, 2), 3) -- 空行は次のブロックの頭
  eq(render.row_for_line(doc, 3), 3)
  eq(render.row_for_line(doc, 4), 4)
  eq(render.row_for_line(doc, 7), 6)
  eq(render.row_for_line(doc, 8), 7)
end)

test("変わっていないブロックは前回の結果を使い回す", function()
  local lines = { "段落A", "", "段落B" }
  local ctx = { width = 40, soft_break = "newline", budoux = false }
  render.new_generation()
  local d1 = render.layout(lines, ctx)
  render.new_generation()
  lines[3] = "段落B改"
  local d2 = render.layout(lines, ctx)
  eq(d2.lines, { "段落A", "", "段落B改" })
  eq(d1.lines[1], d2.lines[1])
end)

test("extmark への変換: apply が行と色を buffer に書く", function()
  local doc = layout "**太** `c`"
  local buf = vim.api.nvim_create_buf(false, true)
  view.apply(buf, doc)
  eq(vim.api.nvim_buf_get_lines(buf, 0, -1, false), { "太 c" })
  local got = {}
  for _, m in ipairs(vim.api.nvim_buf_get_extmarks(buf, view.ns, 0, -1, { details = true })) do
    got[#got + 1] = { m[2], m[3], m[4].end_col, m[4].hl_group }
  end
  table.sort(got, function(a, b)
    return a[2] < b[2]
  end)
  eq(got, { { 0, 0, 3, "MdViewBold" }, { 0, 4, 5, "MdViewCodeSpan" } })
  eq(vim.bo[buf].modifiable, false)
end)

test("長い記事を最後まで組める（例外を出さない・幅を超えない）", function()
  local src = { "---", "title: 長い記事", "---", "" }
  for i = 1, 12 do
    vim.list_extend(src, {
      "## " .. i .. " 日目の記録（見出し）",
      "",
      "日本語の長い段落です。句読点、括弧（かっこ）、English words と `code` と **太字** を混ぜて、折り返しの幅を超えるまで書きます。",
      "次の行は[リンク](https://example.com/a/very/long/path?with=query)で始まります。",
      "",
      "- 箇条書き",
      "  1. 入れ子の番号",
      "",
      "> 引用の中の文章です。",
      "",
    })
  end
  render.new_generation()
  local doc = render.layout(src, { width = 60, soft_break = "newline", budoux = false })
  ok(#doc.lines > 50)
  for _, l in ipairs(doc.lines) do
    ok(vim.api.nvim_strwidth(l) <= 60, "幅を超えた: " .. l)
  end
end)
