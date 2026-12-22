--- 行内の記法（太字・斜体・取り消し線・コード・リンク・画像・<br>）を、
--- 「文字列と色の組」の並び（run）に直す。
---
--- run = { text = string, hl = string[]? }   … 表示する文字と、重ねる色の名前
--- run = { br = true }                        … 強制改行
--- 画像は run にせず images に集める（段落の後ろに置く）。

local M = {}

local HL = {
  bold = "MdViewBold",
  italic = "MdViewItalic",
  strike = "MdViewStrike",
  code = "MdViewCodeSpan",
  link = "MdViewLink",
}
M.HL = HL

---@param hls string[]?
---@param name string
---@return string[]
local function with(hls, name)
  local t = {}
  if hls then
    for i = 1, #hls do
      t[i] = hls[i]
    end
  end
  t[#t + 1] = name
  return t
end

--- `[` の位置 i から、対応する `]` と直後の `(...)` を読む。
---@return string? text, string? dest, integer? next_i
local function match_link(s, i)
  local depth, j, n = 0, i, #s
  while j <= n do
    local c = s:byte(j)
    if c == 92 then -- backslash
      j = j + 1
    elseif c == 91 then -- [
      depth = depth + 1
    elseif c == 93 then -- ]
      depth = depth - 1
      if depth == 0 then break end
    end
    j = j + 1
  end
  if j > n or s:byte(j + 1) ~= 40 then return nil end -- "("
  local text = s:sub(i + 1, j - 1)
  local k, pdepth = j + 2, 1
  while k <= n do
    local c = s:byte(k)
    if c == 92 then
      k = k + 1
    elseif c == 40 then
      pdepth = pdepth + 1
    elseif c == 41 then
      pdepth = pdepth - 1
      if pdepth == 0 then break end
    end
    k = k + 1
  end
  if k > n then return nil end
  local inner = vim.trim(s:sub(j + 2, k - 1))
  -- タイトル（"..."）を落とす。<url> 形式も許す
  local dest = inner:match "^<([^>]*)>" or inner:match "^(%S+)" or ""
  return text, dest, k + 1
end

local function is_alnum(b)
  return b and ((b >= 48 and b <= 57) or (b >= 65 and b <= 90) or (b >= 97 and b <= 122))
end

--- 閉じの区切り（delim）を i 以降から探す。直前が空白でないこと。
local function find_close(s, delim, from)
  local pos = from
  while true do
    local a = s:find(delim, pos, true)
    if not a then return nil end
    local prev = s:byte(a - 1)
    local nextb = s:byte(a + #delim)
    local ok = prev and prev ~= 32 and a > from
    if #delim == 1 then
      -- 1 文字の * が ** の一部なら飛ばす
      if nextb == delim:byte(1) or prev == delim:byte(1) then ok = false end
      -- _ は単語の中（snake_case）では閉じにしない
      if delim == "_" and is_alnum(nextb) then ok = false end
    end
    if ok then return a end
    pos = a + 1
  end
end

local function attr(tag, name)
  return tag:match(name .. [[%s*=%s*"([^"]*)"]]) or tag:match(name .. [[%s*=%s*'([^']*)']])
end

---@param s string
---@param hls string[]?
---@param out table
---@param images table
local function parse(s, hls, out, images)
  local buf = {}
  local function flush()
    if #buf > 0 then
      out[#out + 1] = { text = table.concat(buf), hl = hls }
      buf = {}
    end
  end
  local function emit(text, h)
    flush()
    if text ~= "" then out[#out + 1] = { text = text, hl = h } end
  end

  local i, n = 1, #s
  while i <= n do
    local b = s:byte(i)
    if b == 92 and i < n and s:sub(i + 1, i + 1):match "%p" then -- \x
      buf[#buf + 1] = s:sub(i + 1, i + 1)
      i = i + 2
    elseif b == 96 then -- `
      local ticks = s:match("^`+", i)
      local close = s:find(ticks, i + #ticks, true)
      if close then
        local code = s:sub(i + #ticks, close - 1)
        if #code >= 2 and code:sub(1, 1) == " " and code:sub(-1) == " " then code = code:sub(2, -2) end
        emit(code, with(hls, HL.code))
        i = close + #ticks
      else
        buf[#buf + 1] = ticks
        i = i + #ticks
      end
    elseif b == 33 and s:byte(i + 1) == 91 then -- ![
      local alt, src, j = match_link(s, i + 1)
      if alt then
        flush()
        images[#images + 1] = { alt = alt, src = src }
        i = j
      else
        buf[#buf + 1] = "!"
        i = i + 1
      end
    elseif b == 91 then -- [
      local text, _, j = match_link(s, i)
      if text then
        flush()
        parse(text, with(hls, HL.link), out, images)
        i = j
      else
        buf[#buf + 1] = "["
        i = i + 1
      end
    elseif b == 60 then -- <
      local tag = s:match("^<[^<>]*>", i)
      if not tag then
        buf[#buf + 1] = "<"
        i = i + 1
      else
        local lower = tag:lower()
        if lower:match "^<br%s*/?>$" then
          flush()
          out[#out + 1] = { br = true }
        elseif lower:match "^<img[%s/>]" then
          local src = attr(tag, "src")
          if src then
            flush()
            images[#images + 1] = { alt = attr(tag, "alt") or "", src = src }
          end
        elseif lower:match "^<video[%s/>]" or lower:match "^<source[%s/>]" then
          local src = attr(tag, "src")
          if src then
            flush()
            images[#images + 1] = { alt = "", src = src }
          end
        elseif tag:match "^<https?://[^>]+>$" then
          emit(tag:sub(2, -2), with(hls, HL.link))
        end
        -- その他のタグは落とし、中身の文字だけ残す
        i = i + #tag
      end
    elseif b == 42 or b == 95 or b == 126 then -- * _ ~
      local c = string.char(b)
      local two = s:sub(i, i + 1) == c .. c
      local done = false
      if two then
        local delim = c .. c
        local prevb = s:byte(i - 1)
        local opener_ok = s:byte(i + 2) and s:byte(i + 2) ~= 32 and not (c == "_" and is_alnum(prevb))
        local close = opener_ok and find_close(s, delim, i + 2)
        if close then
          flush()
          parse(s:sub(i + 2, close - 1), with(hls, c == "~" and HL.strike or HL.bold), out, images)
          i = close + 2
          done = true
        end
      elseif c ~= "~" then
        local prevb = s:byte(i - 1)
        local opener_ok = s:byte(i + 1) and s:byte(i + 1) ~= 32 and not (c == "_" and is_alnum(prevb))
        local close = opener_ok and find_close(s, c, i + 1)
        if close then
          flush()
          parse(s:sub(i + 1, close - 1), with(hls, HL.italic), out, images)
          i = close + 1
          done = true
        end
      end
      if not done then
        local run = two and (c .. c) or c
        buf[#buf + 1] = run
        i = i + #run
      end
    elseif b == 104 and (s:find("^https?://", i)) then -- 裸の URL
      local url = s:match("^https?://[^%s<>）」]+", i)
      url = url:gsub("[%.,;:!?%)]+$", "")
      emit(url, with(hls, HL.link))
      i = i + #url
    else
      -- 次の特別な文字までまとめて取る（1 文字ずつより速い）
      local j = s:find("[\\`!%[<%*_~h]", i + 1) or (n + 1)
      buf[#buf + 1] = s:sub(i, j - 1)
      i = j
    end
  end
  flush()
end

--- 行内の記法を run の並びに直す。
---@param s string
---@param hls string[]? 外側から重ねる色
---@return table runs, table images
function M.parse(s, hls)
  local out, images = {}, {}
  parse(s, hls, out, images)
  return out, images
end

--- run の並びから、表示する文字だけをつなぐ（幅の計算などに使う）
function M.plain(runs)
  local t = {}
  for _, r in ipairs(runs) do
    if r.text then t[#t + 1] = r.text end
  end
  return table.concat(t)
end

return M
