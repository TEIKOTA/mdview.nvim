--- Markdown の行の並びを、プレビューの表示行・色の範囲・画像の置き場所に直す。
---
--- 画面には触らない（buffer・window を使わない）ので、テストからそのまま呼べる。
--- 速さのために、ブロック（段落・表・コード等）ごとに結果を覚えておき、
--- 中身と幅が変わっていないブロックは前回の結果を使い回す。

local inline = require "mdview.inline"
local wrap = require "mdview.wrap"
local code = require "mdview.code"

local M = {}

local strwidth = vim.api.nvim_strwidth

-- ============================================================================
-- ブロックに分ける
-- ============================================================================

local function is_blank(l)
  return l:match "^%s*$" ~= nil
end

local function fence_open(l)
  local ind, f, info = l:match "^( ? ? ?)(```+)(.*)$"
  if not f then
    ind, f, info = l:match "^( ? ? ?)(~~~+)(.*)$"
  end
  if f then return f, info, #ind end
end

local function list_marker(l)
  local ind, m, rest = l:match "^(%s*)([-*+])%s+(.*)$"
  if ind then return #ind:gsub("\t", "    "), m, rest, false end
  local ind2, num, delim, rest2 = l:match "^(%s*)(%d+)([.)])%s+(.*)$"
  if ind2 then return #ind2:gsub("\t", "    "), num .. delim, rest2, true end
end

local function is_hr(l)
  local s = l:gsub("%s", "")
  return #s >= 3 and (s:match "^%-+$" or s:match "^%*+$" or s:match "^_+$") and #l - #l:gsub("^ *", "") <= 3
end

local function is_table_delim(l)
  if not l:find("-", 1, true) then return false end
  local s = vim.trim(l)
  if not s:find("|", 1, true) or not s:match "^[|:%-%s]+$" then return false end
  -- 各セルが :?-+:? の形か
  for cell in s:gsub("^|", ""):gsub("|$", ""):gmatch "[^|]+" do
    if not vim.trim(cell):match "^:?%-+:?$" then return false end
  end
  return true
end

local function is_heading(l)
  return l:match "^ ? ? ?#+%s" ~= nil or l:match "^ ? ? ?#+$" ~= nil
end

local function starts_block(lines, i)
  local l = lines[i]
  return is_heading(l)
    or fence_open(l) ~= nil
    or l:match "^ ? ? ?>" ~= nil
    or list_marker(l) ~= nil
    or is_hr(l)
    or l:match "^%s*<!%-%-" ~= nil
    or (lines[i + 1] and l:find("|", 1, true) and is_table_delim(lines[i + 1]))
end

--- 行の並びをブロックに分ける。s, e は 1 始まりの行番号（両端を含む）。
---@param lines string[]
---@param first? integer
---@param last? integer
---@return table blocks
function M.blocks(lines, first, last)
  local blocks = {}
  local i = first or 1
  local n = last or #lines

  -- 先頭の front matter（--- で挟まれた YAML）
  if i == 1 and lines[1] == "---" then
    for j = 2, n do
      if lines[j] == "---" or lines[j] == "..." then
        blocks[#blocks + 1] = { type = "frontmatter", s = 1, e = j }
        i = j + 1
        break
      end
    end
  end

  while i <= n do
    local l = lines[i]
    if is_blank(l) then
      i = i + 1
    elseif l:match "^%s*<!%-%-" then
      local j = i
      while j <= n and not lines[j]:find("-->", 1, true) do
        j = j + 1
      end
      blocks[#blocks + 1] = { type = "comment", s = i, e = math.min(j, n) }
      i = j + 1
    elseif fence_open(l) then
      local f, info, ind = fence_open(l)
      local j = i + 1
      local ch = f:sub(1, 1)
      while j <= n do
        local c = lines[j]:match("^ ? ? ?(" .. (ch == "`" and "`" or "~") .. "+)%s*$")
        if c and #c >= #f then break end
        j = j + 1
      end
      blocks[#blocks + 1] = { type = "code", s = i, e = math.min(j, n), info = info, indent = ind, closed = j <= n }
      i = j + 1
    elseif is_heading(l) then
      blocks[#blocks + 1] = { type = "heading", s = i, e = i }
      i = i + 1
    elseif is_hr(l) then
      blocks[#blocks + 1] = { type = "hr", s = i, e = i }
      i = i + 1
    elseif l:match "^ ? ? ?>" then
      local j = i
      while j + 1 <= n and lines[j + 1]:match "^ ? ? ?>" do
        j = j + 1
      end
      blocks[#blocks + 1] = { type = "quote", s = i, e = j }
      i = j + 1
    elseif lines[i + 1] and i + 1 <= n and l:find("|", 1, true) and is_table_delim(lines[i + 1]) then
      local j = i + 1
      while j + 1 <= n and lines[j + 1]:find("|", 1, true) and not is_blank(lines[j + 1]) do
        j = j + 1
      end
      blocks[#blocks + 1] = { type = "table", s = i, e = j }
      i = j + 1
    elseif list_marker(l) then
      local j = i
      while j + 1 <= n do
        local nl = lines[j + 1]
        if is_blank(nl) then
          -- 空行の後も、字下げされた続きか次の項目なら同じ箇条書き
          local k = j + 2
          while k <= n and is_blank(lines[k]) do
            k = k + 1
          end
          if k <= n and (list_marker(lines[k]) or lines[k]:match "^%s%s+%S") and not is_heading(lines[k]) then
            j = k
          else
            break
          end
        elseif is_heading(nl) or fence_open(nl) or is_hr(nl) or nl:match "^ ? ? ?>" then
          break
        else
          j = j + 1
        end
      end
      blocks[#blocks + 1] = { type = "list", s = i, e = j }
      i = j + 1
    else
      local j = i
      while j + 1 <= n and not is_blank(lines[j + 1]) and not starts_block(lines, j + 1) do
        j = j + 1
      end
      blocks[#blocks + 1] = { type = "para", s = i, e = j }
      i = j + 1
    end
  end
  return blocks
end

-- ============================================================================
-- 段落のつなぎ方
-- ============================================================================

local function last_char(s)
  return s:match "[%z\1-\127\194-\244][\128-\191]*$" or ""
end
local function first_char(s)
  return s:match "^[%z\1-\127\194-\244][\128-\191]*" or ""
end

--- 段落の行を run の並びに直す（改行の扱いを含む）
---@param src string[] 段落の行（記号を取り除いた後）
---@param soft string "newline" | "join"
---@param hls string[]?
---@return table runs, table images
local function para_runs(src, soft, hls)
  local runs, images = {}, {}
  for idx, raw in ipairs(src) do
    local hard = raw:match "  +$" or raw:match "\\$"
    local text = raw:gsub("^%s+", ""):gsub("%s+$", "")
    if hard and text:sub(-1) == "\\" then text = text:sub(1, -2) end
    local r, im = inline.parse(text, hls)
    for _, x in ipairs(r) do
      runs[#runs + 1] = x
    end
    for _, x in ipairs(im) do
      images[#images + 1] = x
    end
    if idx < #src then
      if hard or soft == "newline" then
        runs[#runs + 1] = { br = true }
      else
        local nxt = vim.trim(src[idx + 1])
        local a, b = last_char(text), first_char(nxt)
        if not (strwidth(a) == 2 and strwidth(b) == 2) then runs[#runs + 1] = { text = " ", hl = hls } end
      end
    end
  end
  -- 末尾の改行・空白だけの run を落とす
  while #runs > 0 and (runs[#runs].br or (runs[#runs].text and runs[#runs].text:match "^%s*$")) do
    runs[#runs] = nil
  end
  return runs, images
end

-- ============================================================================
-- ブロックを表示行にする
-- ============================================================================

--- 出力の器。lines と marks（{row, col, end_col, hl}）と line_hls（{row, hl}）と images
local function new_out()
  return { lines = {}, marks = {}, line_hls = {}, images = {} }
end

local function push_wrapped(out, lines, marks)
  local base = #out.lines
  for _, l in ipairs(lines) do
    out.lines[#out.lines + 1] = l
  end
  for _, m in ipairs(marks) do
    out.marks[#out.marks + 1] = { m[1] + base, m[2], m[3], m[4] }
  end
end

--- 画像 1 枚ぶんの行を足す
local function push_image(out, img, ctx, indent)
  local info = ctx.resolve and ctx.resolve(img.src) or nil
  local avail = math.max(4, ctx.width - indent)
  if info and info.state == "ready" and info.w and info.h then
    local cols, rows = M.image_cells(info.w, info.h, avail, ctx.max_rows or 20, ctx.cell)
    local row = #out.lines
    for _ = 1, rows do
      out.lines[#out.lines + 1] = ""
    end
    out.images[#out.images + 1] = {
      row = row,
      col = indent,
      rows = rows,
      cols = cols,
      src = img.src,
      key = info.key,
    }
  else
    local label
    if not info then
      label = "▣ " .. (img.alt ~= "" and img.alt or img.src)
    elseif info.state == "loading" then
      label = "▣ 読み込み中: " .. (img.alt ~= "" and img.alt or img.src)
    else
      label = "▣ 表示できません: " .. img.src
    end
    local line = string.rep(" ", indent) .. label
    out.lines[#out.lines + 1] = line
    out.marks[#out.marks + 1] = { #out.lines - 1, indent, #line, "MdViewImagePlaceholder" }
  end
end

--- 画像の大きさ（マス数）を求める。拡大はしない。
---@param img_w integer 画素
---@param img_h integer 画素
---@param max_cols integer
---@param max_rows integer
---@param cell? { w: number, h: number } 1 マスの画素数
---@return integer cols, integer rows
function M.image_cells(img_w, img_h, max_cols, max_rows, cell)
  cell = cell or { w = 8, h = 16 }
  local scale = math.min(max_cols * cell.w / img_w, max_rows * cell.h / img_h, 1)
  local cols = math.max(1, math.min(max_cols, math.floor(img_w * scale / cell.w + 0.5)))
  local rows = math.max(1, math.min(max_rows, math.floor(img_h * scale / cell.h + 0.5)))
  return cols, rows
end

local renderers = {}

function renderers.frontmatter(out, b, lines)
  local title, tags, in_tags = nil, {}, false
  for i = b.s + 1, b.e - 1 do
    local l = lines[i]
    local t = l:match "^title:%s*(.-)%s*$"
    if t then
      title = t:gsub("^['\"]", ""):gsub("['\"]$", "")
      in_tags = false
    elseif l:match "^tags:" then
      in_tags = true
      local inline_tags = l:match "^tags:%s*%[(.*)%]"
      if inline_tags then
        for tag in inline_tags:gmatch "[^,%s]+" do
          tags[#tags + 1] = tag
        end
      end
    elseif in_tags and l:match "^%s+%-%s*" then
      tags[#tags + 1] = vim.trim(l:match "^%s+%-%s*(.-)%s*$")
    else
      in_tags = false
    end
  end
  if title and title ~= "" then
    out.lines[#out.lines + 1] = title
    out.marks[#out.marks + 1] = { #out.lines - 1, 0, #title, "MdViewTitle" }
  end
  if #tags > 0 then
    local parts = {}
    for _, t in ipairs(tags) do
      parts[#parts + 1] = "#" .. t
    end
    local line = table.concat(parts, " ")
    out.lines[#out.lines + 1] = line
    out.marks[#out.marks + 1] = { #out.lines - 1, 0, #line, "MdViewTag" }
  end
end

local HEADING_ICON = { "", "", "◆ ", "◇ ", "▸ ", "▹ " }

--- 見出しを画像で出す。全部の行が描けていれば true（描けていなければ何も足さずに false）
local function heading_images(out, level, text, ctx)
  local scale = ctx.heading_scale and ctx.heading_scale(level)
  if not scale then return false end
  local runs = inline.parse(text)
  local icon = HEADING_ICON[level]
  -- 画像の 1 行に入る「普通の大きさの桁数」で折り返す
  local ls = wrap.wrap(runs, math.max(4, math.floor(ctx.width / scale) - strwidth(icon)), {
    prefix = { text = icon },
    cont_prefix = { text = string.rep(" ", strwidth(icon)) },
    budoux = ctx.budoux,
  })
  local rows = math.ceil(scale)
  local reqs, all_ready = {}, true
  for i, l in ipairs(ls) do
    local cols = math.max(1, math.min(ctx.width, math.ceil(strwidth(l) * scale)))
    local e = ctx.heading(level, l, cols, rows)
    reqs[i] = { e = e, cols = cols }
    if not (e and e.state == "ready") then all_ready = false end
  end
  if not all_ready then return false end
  for _, r in ipairs(reqs) do
    local row = #out.lines
    for _ = 1, rows do
      out.lines[#out.lines + 1] = ""
    end
    out.images[#out.images + 1] = { row = row, col = 0, rows = rows, cols = r.cols, key = r.e.key, src = "" }
  end
  return true, reqs
end

function renderers.heading(out, b, lines, ctx)
  local hashes, text = lines[b.s]:match "^ ? ? ?(#+)%s*(.-)%s*#*%s*$"
  local level = math.min(#hashes, 6)
  local hl = "MdViewH" .. level
  if ctx.heading then
    local done, reqs = heading_images(out, level, text, ctx)
    if done then
      if level <= 2 then
        local w = 0
        for _, r in ipairs(reqs) do
          w = math.max(w, r.cols)
        end
        local line = string.rep(level == 1 and "━" or "─", math.min(ctx.width, w))
        out.lines[#out.lines + 1] = line
        out.marks[#out.marks + 1] = { #out.lines - 1, 0, #line, hl }
      end
      return
    end
  end
  -- 文字で出す（画像が使えない時・描けるまでの間）
  local runs = inline.parse(text, { hl })
  local icon = HEADING_ICON[level]
  local ls, ms = wrap.wrap(runs, ctx.width - strwidth(icon), {
    prefix = { text = icon, hl = hl },
    cont_prefix = { text = string.rep(" ", strwidth(icon)) },
    budoux = ctx.budoux,
  })
  push_wrapped(out, ls, ms)
  if level <= 2 then
    local w = 0
    for _, l in ipairs(ls) do
      w = math.max(w, strwidth(l))
    end
    local line = string.rep(level == 1 and "━" or "─", math.min(ctx.width, math.max(w, 1)))
    out.lines[#out.lines + 1] = line
    out.marks[#out.marks + 1] = { #out.lines - 1, 0, #line, hl }
  end
end

function renderers.hr(out, _, _, ctx)
  local line = string.rep("─", ctx.width)
  out.lines[#out.lines + 1] = line
  out.marks[#out.marks + 1] = { #out.lines - 1, 0, #line, "MdViewRule" }
end

function renderers.comment() end

function renderers.code(out, b, lines, ctx)
  local lang, file = code.parse_info(b.info)
  local label = file or lang
  if label then
    local line = "  " .. label
    out.lines[#out.lines + 1] = line
    out.marks[#out.marks + 1] = { #out.lines - 1, 0, #line, "MdViewCodeLabel" }
    out.line_hls[#out.line_hls + 1] = { #out.lines - 1, "MdViewCodeBlock" }
  end
  local body = {}
  local last = b.closed and b.e - 1 or b.e
  for i = b.s + 1, last do
    local l = lines[i]
    if b.indent > 0 then l = l:gsub("^" .. string.rep(" ", b.indent), "", 1) end
    body[#body + 1] = (l:gsub("\t", "    "))
  end
  local base = #out.lines
  local pad = "  "
  for _, l in ipairs(body) do
    out.lines[#out.lines + 1] = pad .. l
    out.line_hls[#out.line_hls + 1] = { #out.lines - 1, "MdViewCodeBlock" }
  end
  if #body == 0 then
    out.lines[#out.lines + 1] = pad
    out.line_hls[#out.line_hls + 1] = { #out.lines - 1, "MdViewCodeBlock" }
  end
  for _, m in ipairs(code.highlight(body, lang)) do
    out.marks[#out.marks + 1] = { base + m[1], m[2] + #pad, m[3] + #pad, m[4] }
  end
  -- 元の行 → 表示行の対応（コードは 1 行ずつ対応する）
  -- off は「ブロックの先頭の行から何行目か」（0 始まり。0 は ``` の行）
  local has_label = label ~= nil
  out.row_of = function(off)
    off = off - 1
    if has_label then off = off + 1 end
    return math.max(0, off)
  end
end

function renderers.para(out, b, lines, ctx)
  local src = {}
  for i = b.s, b.e do
    src[#src + 1] = lines[i]
  end
  local runs, images = para_runs(src, ctx.soft_break)
  if #runs > 0 then
    local ls, ms = wrap.wrap(runs, ctx.width, { budoux = ctx.budoux })
    push_wrapped(out, ls, ms)
  end
  for _, img in ipairs(images) do
    push_image(out, img, ctx, 0)
  end
end

function renderers.quote(out, b, lines, ctx)
  local inner = {}
  for i = b.s, b.e do
    inner[#inner + 1] = (lines[i]:gsub("^ ? ? ?> ?", "", 1))
  end
  local sub = M.layout(inner, vim.tbl_extend("force", ctx, { width = ctx.width - 2 }))
  local bar = "▌ "
  local base = #out.lines
  for _, l in ipairs(sub.lines) do
    out.lines[#out.lines + 1] = bar .. l
    out.marks[#out.marks + 1] = { #out.lines - 1, 0, #bar, "MdViewQuoteBar" }
    out.line_hls[#out.line_hls + 1] = { #out.lines - 1, "MdViewQuote" }
  end
  for _, m in ipairs(sub.marks) do
    out.marks[#out.marks + 1] = { base + m[1], m[2] + #bar, m[3] + #bar, m[4] }
  end
  for _, im in ipairs(sub.images) do
    out.images[#out.images + 1] = vim.tbl_extend("force", im, { row = base + im.row, col = im.col + 2 })
  end
end

local BULLETS = { "•", "◦", "▪" }

function renderers.list(out, b, lines, ctx)
  -- 項目を集める: { indent, marker, ordered, text_lines }
  local items = {}
  for i = b.s, b.e do
    local l = lines[i]
    local ind, m, rest, ordered = list_marker(l)
    if ind then
      items[#items + 1] = { indent = ind, marker = m, ordered = ordered, text = { rest } }
    elseif not is_blank(l) and #items > 0 then
      local t = items[#items].text
      t[#t + 1] = l
    end
  end
  -- 字下げの深さを段に直す
  local stack = {}
  for _, it in ipairs(items) do
    while #stack > 0 and stack[#stack] > it.indent do
      stack[#stack] = nil
    end
    if #stack == 0 or stack[#stack] < it.indent then stack[#stack + 1] = it.indent end
    it.depth = #stack
  end
  for _, it in ipairs(items) do
    local marker
    local text = it.text
    local first = text[1]
    local check = first:match "^%[([ xX])%]%s+"
    if check then text[1] = first:gsub("^%[[ xX]%]%s+", "", 1) end
    if check then
      marker = check == " " and "☐" or "☑"
    elseif it.ordered then
      marker = it.marker
    else
      marker = BULLETS[(it.depth - 1) % #BULLETS + 1]
    end
    local indent = string.rep("  ", it.depth - 1)
    local ptext = indent .. marker .. " "
    local pw = strwidth(ptext)
    local runs, images = para_runs(text, ctx.soft_break)
    local ls, ms = wrap.wrap(runs, ctx.width - pw, {
      prefix = { text = ptext, hl = "MdViewListMarker" },
      cont_prefix = { text = string.rep(" ", pw) },
      budoux = ctx.budoux,
    })
    -- 前置きの字下げ部分には色を付けない
    for _, m in ipairs(ms) do
      if m[4] == "MdViewListMarker" then m[2] = #indent end
    end
    push_wrapped(out, ls, ms)
    for _, img in ipairs(images) do
      push_image(out, img, ctx, pw)
    end
  end
end

local function split_row(l)
  local s = vim.trim(l)
  s = s:gsub("^|", ""):gsub("|$", "")
  local cells, cur, i = {}, {}, 1
  local in_code = false
  while i <= #s do
    local c = s:sub(i, i)
    if c == "\\" and s:sub(i + 1, i + 1) == "|" then
      cur[#cur + 1] = "|"
      i = i + 2
    else
      if c == "`" then in_code = not in_code end
      if c == "|" and not in_code then
        cells[#cells + 1] = vim.trim(table.concat(cur))
        cur = {}
      else
        cur[#cur + 1] = c
      end
      i = i + 1
    end
  end
  cells[#cells + 1] = vim.trim(table.concat(cur))
  return cells
end

function renderers.table(out, b, lines)
  local aligns = {}
  for i, c in ipairs(split_row(lines[b.s + 1])) do
    local l, r = c:sub(1, 1) == ":", c:sub(-1) == ":"
    aligns[i] = (l and r) and "center" or r and "right" or "left"
  end
  local rows = {}
  for i = b.s, b.e do
    if i ~= b.s + 1 then
      local cells = {}
      for ci, c in ipairs(split_row(lines[i])) do
        local runs = inline.parse(c)
        local t, ms, col = {}, {}, 0
        for _, r in ipairs(runs) do
          if r.text then
            t[#t + 1] = r.text
            if r.hl then
              for _, h in ipairs(r.hl) do
                ms[#ms + 1] = { col, col + #r.text, h }
              end
            end
            col = col + #r.text
          end
        end
        local text = table.concat(t)
        cells[ci] = { text = text, w = strwidth(text), marks = ms }
      end
      rows[#rows + 1] = cells
    end
  end
  local ncol = #aligns
  for _, r in ipairs(rows) do
    ncol = math.max(ncol, #r)
  end
  local widths = {}
  for c = 1, ncol do
    widths[c] = 1
    for _, r in ipairs(rows) do
      if r[c] then widths[c] = math.max(widths[c], r[c].w) end
    end
  end
  local SEP = "│"
  local function row_line(cells, is_head)
    local parts, col = {}, 0
    local row = #out.lines
    local function add(s, hl)
      parts[#parts + 1] = s
      if hl then out.marks[#out.marks + 1] = { row, col, col + #s, hl } end
      col = col + #s
    end
    add(SEP, "MdViewTableBorder")
    for c = 1, ncol do
      local cell = cells[c] or { text = "", w = 0, marks = {} }
      local space = widths[c] - cell.w
      local left = aligns[c] == "right" and space or aligns[c] == "center" and math.floor(space / 2) or 0
      add(" " .. string.rep(" ", left))
      local start = col
      add(cell.text, is_head and "MdViewTableHead" or nil)
      for _, m in ipairs(cell.marks) do
        out.marks[#out.marks + 1] = { row, start + m[1], start + m[2], m[3] }
      end
      add(string.rep(" ", space - left) .. " ")
      add(SEP, "MdViewTableBorder")
    end
    out.lines[#out.lines + 1] = table.concat(parts)
  end
  local function rule(l, m, r)
    local parts = { l }
    for c = 1, ncol do
      parts[#parts + 1] = string.rep("─", widths[c] + 2)
      parts[#parts + 1] = c < ncol and m or r
    end
    local line = table.concat(parts)
    out.lines[#out.lines + 1] = line
    out.marks[#out.marks + 1] = { #out.lines - 1, 0, #line, "MdViewTableBorder" }
  end
  rule("┌", "┬", "┐")
  for i, r in ipairs(rows) do
    row_line(r, i == 1)
    if i == 1 then rule("├", "┼", "┤") end
  end
  rule("└", "┴", "┘")
end

-- ============================================================================
-- 全体を組む
-- ============================================================================

local cache, next_cache = {}, {}

--- 1 回の更新ごとに呼ぶ。今回使わなかったブロックの記憶を捨てる（増え続けないように）。
function M.new_generation()
  cache = next_cache
  next_cache = {}
  wrap.new_generation()
  code.new_generation()
end

--- 画像の状態はブロックの中身の外にあるので、覚える鍵に混ぜる
local function media_signature(b, lines, ctx)
  if not ctx.resolve then return "" end
  local sig = {}
  for i = b.s, b.e do
    local l = lines[i]
    if l:find("![", 1, true) or l:find("<img", 1, true) or l:find("<video", 1, true) or l:find("<source", 1, true) then
      local _, images = inline.parse(l)
      for _, img in ipairs(images) do
        local info = ctx.resolve(img.src)
        sig[#sig + 1] = info and (info.state .. ":" .. tostring(info.key) .. ":" .. tostring(info.w) .. "x" .. tostring(
          info.h
        )) or "-"
      end
    end
  end
  return table.concat(sig, ",")
end

--- ブロックを 1 つ表示行にする（覚えていれば使い回す）
local function render_block(b, lines, ctx)
  local key
  if b.type ~= "frontmatter" then
    key = table.concat({
      b.type,
      ctx.width,
      ctx.soft_break,
      tostring(ctx.budoux),
      media_signature(b, lines, ctx),
      -- 見出しの画像が描けるたびに変わる（描けたら組み直す）
      (b.type == "heading" and ctx.heading) and tostring(ctx.heading_generation) or "",
      table.concat(lines, "\n", b.s, b.e),
    }, "\0")
    local hit = next_cache[key] or cache[key]
    if hit then
      next_cache[key] = hit
      return hit
    end
  end
  local out = new_out()
  renderers[b.type](out, b, lines, ctx)
  if key then next_cache[key] = out end
  return out
end

--- 行の並びを表示に組む。
---@param lines string[]
---@param ctx table { width, soft_break, budoux?, resolve?, max_rows?, cell? }
---@return table doc { lines, marks, line_hls, images, map, blocks }
function M.layout(lines, ctx)
  local doc = { lines = {}, marks = {}, line_hls = {}, images = {}, blocks = {} }
  local blocks = M.blocks(lines)
  for _, b in ipairs(blocks) do
    local out = render_block(b, lines, ctx)
    if #out.lines > 0 then
      if #doc.lines > 0 then doc.lines[#doc.lines + 1] = "" end
      local base = #doc.lines
      local dl, dm, dh, di = doc.lines, doc.marks, doc.line_hls, doc.images
      for i = 1, #out.lines do
        dl[base + i] = out.lines[i]
      end
      for _, m in ipairs(out.marks) do
        dm[#dm + 1] = { m[1] + base, m[2], m[3], m[4] }
      end
      for _, h in ipairs(out.line_hls) do
        dh[#dh + 1] = { h[1] + base, h[2] }
      end
      for _, im in ipairs(out.images) do
        di[#di + 1] = {
          row = im.row + base,
          col = im.col,
          rows = im.rows,
          cols = im.cols,
          src = im.src,
          key = im.key,
        }
      end
      doc.blocks[#doc.blocks + 1] = { s = b.s, e = b.e, row = base, nrows = #out.lines, row_of = out.row_of }
    else
      doc.blocks[#doc.blocks + 1] = { s = b.s, e = b.e, row = #doc.lines, nrows = 0 }
    end
  end
  return doc
end

--- 元の行番号（1 始まり）から、表示の行（0 始まり）を引く。
--- 段落の中は行数の比で割り振る。ブロックの間の空行は次のブロックの頭に寄せる。
---@param doc table
---@param lnum integer
---@return integer
function M.row_for_line(doc, lnum)
  local blocks = doc.blocks
  local lo, hi = 1, #blocks
  local found
  -- 二分探索で lnum 以下に始まる最後のブロックを探す
  while lo <= hi do
    local mid = math.floor((lo + hi) / 2)
    if blocks[mid].s <= lnum then
      found = mid
      lo = mid + 1
    else
      hi = mid - 1
    end
  end
  if not found then return 0 end
  local b = blocks[found]
  if lnum > b.e then
    local nb = blocks[found + 1]
    return nb and nb.row or math.max(0, #doc.lines - 1)
  end
  if b.nrows == 0 then return b.row end
  if b.row_of then return math.min(b.row + b.nrows - 1, b.row + b.row_of(lnum - b.s)) end
  local span = b.e - b.s + 1
  return b.row + math.floor((lnum - b.s) * b.nrows / span)
end

--- row_for_line の逆。表示の行（0 始まり）から、元の行番号（1 始まり）を引く。
--- 段落の中は行数の比で割り振る（row_of のある段落でも比で近似する）。ブロックの間の空行は前のブロックの終わりに寄せる。
---@param doc table
---@param row integer
---@param frac? boolean true なら段落の中を小数で返す（ブラウザの追従で、段落の中も少しずつ動かすため）
---@return number
function M.line_for_row(doc, row, frac)
  local blocks = doc.blocks
  local found
  for i = #blocks, 1, -1 do
    if blocks[i].nrows > 0 and blocks[i].row <= row then
      found = blocks[i]
      break
    end
  end
  if not found then return blocks[1] and blocks[1].s or 1 end
  if row >= found.row + found.nrows then return found.e end
  local span = found.e - found.s + 1
  local at = (row - found.row) * span / found.nrows
  return found.s + (frac and at or math.floor(at))
end

return M
