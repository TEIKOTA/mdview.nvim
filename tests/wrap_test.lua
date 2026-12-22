local wrap = require "mdview.wrap"
local test, eq, ok = T.test, T.eq, T.ok

local function w(text, width, opts)
  local lines = wrap.wrap({ { text = text } }, width, opts)
  return lines
end

test("行頭禁則: 。と、を行頭に出さず、前の字ごと追い出す", function()
  wrap._set_parser(false)
  -- 幅 6 だと素直に切れば「あいうえおか」「。きく」になる
  eq(w("あいうえおか。きく", 12), { "あいうえお", "か。きく" })
  eq(w("あいうえおか、き", 12), { "あいうえお", "か、き" })
end)

test("行頭禁則: 小書きの仮名・長音・閉じ括弧も行頭に出さない", function()
  wrap._set_parser(false)
  eq(w("あいうえおっか", 10), { "あいうえ", "おっか" })
  eq(w("あいうえおーか", 10), { "あいうえ", "おーか" })
  eq(w("あいうえお」か", 10), { "あいうえ", "お」か" })
end)

test("行末禁則: 開き括弧を行末に残さない", function()
  wrap._set_parser(false)
  eq(w("あいうえ「おか」", 10), { "あいうえ", "「おか」" })
end)

test("分離禁止: …… の間で分けない", function()
  wrap._set_parser(false)
  -- 幅 9 だと「あいうえ…」「…か」と分かれるところを、2 つ続けたまま次の行へ送る
  eq(w("あいうえ……か", 9), { "あいうえ", "……か" })
end)

test("英単語は途中で分けず、空白で折り返す。長すぎる語は幅で切る", function()
  wrap._set_parser(false)
  eq(w("hello world foo", 11), { "hello world", "foo" })
  eq(w("abcdefghij", 4), { "abcd", "efgh", "ij" })
end)

test("どの行も幅を超えない（記事の 1 段落で確かめる）", function()
  wrap._set_parser(false)
  local text = "親友と「どこかで自転車で四国一周したいよね」と、よく話していて2026年の夏に行く目処を立てていました。"
  for width = 6, 40 do
    for _, l in ipairs(w(text, width)) do
      ok(vim.api.nvim_strwidth(l) <= width, width .. ": " .. l)
      ok(not wrap._NO_START[l:match "^[%z\1-\127\194-\244][\128-\191]*"], "行頭禁則: " .. l)
    end
  end
end)

test("BudouX があれば文節の境目で折り返す", function()
  -- 偽の parser: 決まった文節に分ける
  wrap._set_parser {
    parse = function(_, text)
      if text == "今日は天気がいいから散歩しましょう。" then return { "今日は", "天気が", "いいから", "散歩しましょう。" } end
      return { text }
    end,
  }
  eq(w("今日は天気がいいから散歩しましょう。", 16), { "今日は天気が", "いいから", "散歩しましょう。" })
  wrap._set_parser(false)
  -- 無ければ文字単位（禁則つき）
  eq(w("今日は天気がいいから散歩しましょう。", 16), { "今日は天気がいい", "から散歩しましょ", "う。" })
end)

test("BudouX の文節が幅より長ければ、文字単位に落とす", function()
  wrap._set_parser {
    parse = function(_, text)
      return { text }
    end,
  }
  eq(w("あいうえおかきくけこ", 8), { "あいうえ", "おかきく", "けこ" })
  wrap._set_parser(false)
end)

test("色の範囲は折り返し後の行と桁に付け直す", function()
  wrap._set_parser(false)
  local lines, marks = wrap.wrap({ { text = "あい" }, { text = "うえお", hl = { "B" } } }, 6, { prefix = { text = "> ", hl = "P" } })
  eq(lines, { "> あいう", "> えお" })
  eq(marks, {
    { 0, 0, 2, "P" },
    { 0, 2 + 6, 2 + 9, "B" },
    { 1, 0, 2, "P" },
    { 1, 2, 2 + 6, "B" },
  })
end)

test("強制改行（<br>）で行を分ける", function()
  wrap._set_parser(false)
  eq(wrap.wrap({ { text = "あ" }, { br = true }, { text = "い" } }, 10), { "あ", "い" })
end)
