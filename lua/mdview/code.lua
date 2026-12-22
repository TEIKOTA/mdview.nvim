--- コードブロックの色付け（treesitter）。
--- 言語の parser が入っていなければ色を付けずに返す。結果は中身ごとに覚える。

local M = {}

local ALIAS = {
  sh = "bash",
  shell = "bash",
  zsh = "bash",
  console = "bash",
  js = "javascript",
  ts = "typescript",
  py = "python",
  rb = "ruby",
  yml = "yaml",
  md = "markdown",
  vim = "vim",
  viml = "vim",
  ["c++"] = "cpp",
  jsonc = "json",
}

--- Qiita の ```lua:init.lua のような書き方から言語名を取り出す
---@param info string
---@return string? lang, string? filename
function M.parse_info(info)
  info = vim.trim(info or "")
  if info == "" then return nil end
  local lang, file = info:match "^([^:%s]+):(%S+)"
  if not lang then lang = info:match "^(%S+)" end
  return lang, file
end

local available = {}
local function has_parser(lang)
  local v = available[lang]
  if v == nil then
    v = pcall(vim.treesitter.language.add, lang) and pcall(vim.treesitter.query.get, lang, "highlights") or false
    if v then v = vim.treesitter.query.get(lang, "highlights") ~= nil end
    available[lang] = v
  end
  return v
end

local cache, next_cache = {}, {}
function M.new_generation()
  cache = next_cache
  next_cache = {}
end

--- 色の範囲を返す: { row, col, end_col, hl } の並び（row はコードの中で 0 始まり）
---@param code_lines string[]
---@param lang string?
---@return table
function M.highlight(code_lines, lang)
  if not lang then return {} end
  lang = ALIAS[lang:lower()] or lang:lower()
  local ft_lang = vim.treesitter.language.get_lang(lang) or lang
  local text = table.concat(code_lines, "\n")
  local key = ft_lang .. "\0" .. text
  local hit = next_cache[key] or cache[key]
  if hit then
    next_cache[key] = hit
    return hit
  end
  local marks = {}
  if has_parser(ft_lang) then
    local ok = pcall(function()
      local parser = vim.treesitter.get_string_parser(text, ft_lang)
      local tree = parser:parse()[1]
      local query = vim.treesitter.query.get(ft_lang, "highlights")
      for id, node in query:iter_captures(tree:root(), text, 0, -1) do
        local name = query.captures[id]
        if name ~= "spell" and name ~= "nospell" and not name:match "^_" then
          local sr, sc, er, ec = node:range()
          local hl = "@" .. name .. "." .. ft_lang
          for r = sr, er do
            local c0 = (r == sr) and sc or 0
            local c1 = (r == er) and ec or #(code_lines[r + 1] or "")
            if c1 > c0 then marks[#marks + 1] = { r, c0, c1, hl } end
          end
        end
      end
    end)
    if not ok then marks = {} end
  end
  next_cache[key] = marks
  return marks
end

return M
