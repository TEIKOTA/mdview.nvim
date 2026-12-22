--- 日本語の禁則（JIS X 4051 の行頭・行末禁則と分離禁止、追い出し）と、
--- BudouX の文節で折り返す。
---
--- 入力は inline.lua の run の並び、出力は表示行と色の範囲（extmark の元）。
--- BudouX（delphinus/budoux.lua）は初めて折り返す時に require する。無ければ禁則だけ。

local M = {}

local api = vim.api

-- 行頭に来てはいけない文字（JIS X 4051 の行頭禁則。小書きの仮名・長音も含める）
local NO_START = {}
for c in
  ([[、。，．,.・：；:;？！?!‼⁇⁈⁉゛゜ヽヾゝゞ々〻ー）］｝」』】〕〉》〙〗〟’”｠»)]}ぁぃぅぇぉっゃゅょゎゕゖァィゥェォッャュョヮヵヶㇰㇱㇲㇳㇴㇵㇶㇷㇸㇹㇺㇻㇼㇽㇾㇿ‐゠–〜～％%‰℃]]):gmatch "[%z\1-\127\194-\244][\128-\191]*"
do
  NO_START[c] = true
end
-- 行末に来てはいけない文字（行末禁則）
local NO_END = {}
for c in ([[（［｛「『【〔〈《〘〖〝‘“｟«([{￥＄＃#$]]):gmatch "[%z\1-\127\194-\244][\128-\191]*" do
  NO_END[c] = true
end
-- 2 つ続いた時に間で分けない文字（分離禁止）
local INSEPARABLE = { ["—"] = true, ["―"] = true, ["…"] = true, ["‥"] = true }
M._NO_START, M._NO_END = NO_START, NO_END

local width_cache = {}
local function cwidth(ch)
  local w = width_cache[ch]
  if not w then
    w = api.nvim_strwidth(ch)
    width_cache[ch] = w
  end
  return w
end
M.width = cwidth

--- 日本語（全角）として扱う文字か。幅 2 を目安にする（速さのため）。
local function is_wide(ch)
  return cwidth(ch) == 2
end

-- BudouX の読み込み。false は「試したが無い」。
local parser = nil
local budoux_cache = {}

---@return table|false
local function get_parser()
  if parser == nil then
    local ok, budoux = pcall(require, "budoux")
    parser = ok and budoux.load_default_japanese_parser() or false
  end
  return parser
end

--- テスト用: BudouX を差し替える（false で「無い」扱い）
function M._set_parser(p)
  parser = p
  budoux_cache = {}
end

--- 折り返しを 1 回ぶん組み直すごとに呼ぶ。使われなかった文節の記憶を捨てる。
local budoux_next = {}
function M.new_generation()
  budoux_cache = budoux_next
  budoux_next = {}
end

local function budoux_parse(text)
  local r = budoux_next[text] or budoux_cache[text]
  if not r then r = parser:parse(text) end
  budoux_next[text] = r
  return r
end

local function is_space(ch)
  return ch == " " or ch == "\t" or ch == "　"
end

local function is_ascii_alnum(ch)
  return #ch == 1 and ch:match "%w" ~= nil
end

--- chars の各位置 k について「k の前で改行してよいか」を求める。
--- phrase は文節単位（BudouX があれば文節、無ければ全角の文字ごと）、
--- char は文字単位（文節に収まらない時の逃げ道）。どちらも禁則は守る。
local function break_opportunities(chars, use_budoux)
  local n = #chars
  local phrase, char = {}, {}
  local kinsoku_ok = {}
  for k = 2, n do
    local a, b = chars[k - 1], chars[k]
    local ok = not (NO_START[b] or NO_END[a] or cwidth(b) == 0 or (a == b and INSEPARABLE[b]))
    kinsoku_ok[k] = ok
    if is_space(b) then
      phrase[k], char[k] = false, false
    elseif is_space(a) then
      phrase[k], char[k] = ok, ok
    elseif not is_wide(a) and not is_wide(b) then
      -- 英数字の単語の中では分けない
      phrase[k], char[k] = false, false
    else
      phrase[k], char[k] = ok, ok
    end
  end

  if use_budoux then
    -- 全角を含む「空白で区切られた塊」ごとに文節に分け、文節の境目だけを残す
    local k = 1
    while k <= n do
      if is_space(chars[k]) then
        k = k + 1
      else
        local s = k
        local wide = false
        while k <= n and not is_space(chars[k]) do
          if is_wide(chars[k]) then wide = true end
          k = k + 1
        end
        if wide and k - s > 1 then
          local text = table.concat(chars, "", s, k - 1)
          local boundary = {}
          local pos = s
          for _, chunk in ipairs(budoux_parse(text)) do
            -- 文字数で進める
            local cnt = 0
            for _ in chunk:gmatch "[%z\1-\127\194-\244][\128-\191]*" do
              cnt = cnt + 1
            end
            pos = pos + cnt
            boundary[pos] = true
          end
          for j = s + 1, k - 1 do
            if not boundary[j] then
              phrase[j] = false
            elseif kinsoku_ok[j] and not (is_ascii_alnum(chars[j - 1]) and is_ascii_alnum(chars[j])) then
              phrase[j] = true
            end
          end
        end
      end
    end
  end
  return phrase, char
end

--- run の並びを幅 width で折り返す。
---@param runs table inline.lua の run
---@param width integer 本文に使える表示幅（前置きの分は含めない）
---@param opts? { prefix?: table, cont_prefix?: table }  前置き { text, hl? }
---@return string[] lines
---@return table marks  { row(0 始まり), col, end_col, hl }
function M.wrap(runs, width, opts)
  opts = opts or {}
  local prefix = opts.prefix or { text = "" }
  local cont = opts.cont_prefix or prefix
  local use_budoux = opts.budoux ~= false and get_parser() and true or false
  width = math.max(width, 4)

  local lines, marks = {}, {}

  -- 強制改行で区切った区間ごとに処理する
  local segments, cur = {}, {}
  for _, r in ipairs(runs) do
    if r.br then
      segments[#segments + 1] = cur
      cur = {}
    else
      cur[#cur + 1] = r
    end
  end
  segments[#segments + 1] = cur

  local first_line = true
  for _, seg in ipairs(segments) do
    local chars, owner = {}, {}
    for ri, r in ipairs(seg) do
      for ch in r.text:gmatch "[%z\1-\127\194-\244][\128-\191]*" do
        if ch == "\t" then ch = " " end
        chars[#chars + 1] = ch
        owner[#chars] = ri
      end
    end
    local n = #chars
    local phrase, char = break_opportunities(chars, use_budoux)

    local function emit(a, b)
      local p = first_line and prefix or cont
      first_line = false
      while b >= a and is_space(chars[b]) do
        b = b - 1
      end
      local row = #lines
      local parts = { p.text }
      local col = #p.text
      if p.hl and #p.text > 0 then marks[#marks + 1] = { row, 0, col, p.hl } end
      local k = a
      while k <= b do
        local ri = owner[k]
        local start = col
        while k <= b and owner[k] == ri do
          parts[#parts + 1] = chars[k]
          col = col + #chars[k]
          k = k + 1
        end
        local hl = seg[ri].hl
        if hl and col > start then
          for _, h in ipairs(hl) do
            marks[#marks + 1] = { row, start, col, h }
          end
        end
      end
      lines[#lines + 1] = table.concat(parts)
    end

    if n == 0 then
      emit(1, 0)
    else
      local line_start, w, k = 1, 0, 1
      local last_phrase, last_char
      while k <= n do
        local cw = cwidth(chars[k])
        if k > line_start then
          if phrase[k] then last_phrase = k end
          if char[k] then last_char = k end
        end
        if w + cw > width and k > line_start then
          local brk
          if is_space(chars[k]) then
            brk = k
          elseif last_phrase then
            brk = last_phrase
          elseif last_char then
            brk = last_char
          else
            brk = k
          end
          emit(line_start, brk - 1)
          line_start = brk
          while line_start <= n and is_space(chars[line_start]) do
            line_start = line_start + 1
          end
          k, w, last_phrase, last_char = line_start, 0, nil, nil
        else
          w = w + cw
          k = k + 1
        end
      end
      if line_start <= n then emit(line_start, n) end
    end
  end
  return lines, marks
end

return M
