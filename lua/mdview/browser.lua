--- 仕上げの確認をブラウザで開く（<leader>mb / :MdViewBrowser）。同じ md でもう一度呼ぶと、開いたタブを閉じる。
---
--- 種類（provider）は設定の browser.providers に並べる。上から match を試し、最初に root を返したものを使う。provider の形:
---   { name, match = fun(abs_path): root?, ensure = string[], path = fun(abs_path): string }
--- - ensure: root で走らせるコマンド。サーバが立っていなければ立て（nvim から切り離して動かす。nvim を閉じても止まらない）、
---   stdout の最後の URL の行にサーバの URL を出して終わる。サーバの起動・port・作り直しは、このコマンドの側が受け持つ
--- - path: 開くページの、サーバの URL からのパス
--- タブの開け閉めは tabs.lua（開いたタブの ID を覚えて、そのタブだけを閉じる）。

local M = {}

--- 差し替え口（テスト用）
M.deps = {
  --- callback(終了コード, stdout, stderr)
  --- 立ち上げ（取り込み・起動待ち）より長く待たない。止まっても、その md の待ちが解ける
  run = function(cmd, cwd, callback)
    vim.system(cmd, { cwd = cwd, text = true, timeout = 180000 }, function(res)
      vim.schedule(function()
        callback(res.code, res.stdout or "", res.stderr or "")
      end)
    end)
  end,
  tabs = function()
    return require "mdview.tabs"
  end,
  --- 開いた後、nvim のスクロールに合わせてページを動かし始める（scroll.lua）
  follow = function()
    local scroll = require "mdview.scroll"
    if not scroll.deps.enabled() then return end
    scroll.enable()
    scroll.schedule(scroll.deps.after_open_ms, true)
  end,
  notify = function(msg, level)
    vim.notify(msg, level)
  end,
  --- ensure が長引いた時に「立ち上げています」と出すまでの時間（ms）
  slow_ms = 800,
}

--- ensure を待っている md のパス（その間に押されても重ねて走らせない）
local pending = {}

--- path に合う provider と root を探す
function M.find(path, providers)
  for _, p in ipairs(providers) do
    local root = p.match(path)
    if root then return p, root end
  end
end

--- stdout の最後の URL の行
local function last_url(out)
  local url
  for line in out:gmatch "[^\n]+" do
    local u = vim.trim(line):match "^(https?://%S+)$"
    if u then url = u end
  end
  return url and (url:gsub("/+$", ""))
end

--- path の md をブラウザで開く。mb で開いたタブが残っていれば、それを閉じる。
---@param path string md の絶対パス
---@param providers table
---@return string? what "toggled" / "pending" / nil（対象外）
function M.open(path, providers)
  local d = M.deps
  local p, root = M.find(path, providers)
  if not p then
    d.notify("mdview: このファイルに合うブラウザ表示がありません: " .. path, vim.log.levels.INFO)
    return nil
  end
  if pending[path] then
    d.notify("mdview: プレビューのサーバの立ち上がりを待っています", vim.log.levels.INFO)
    return "pending"
  end
  local tabs = d.tabs()
  pending[path] = true
  tabs.close(path, function(closed, reason)
    if reason then d.notify("mdview: 前のタブを閉じられませんでした: " .. reason, vim.log.levels.WARN) end
    if closed then
      pending[path] = nil
      return
    end
    local done = false
    vim.defer_fn(function()
      if not done then d.notify("mdview: " .. p.name .. " のプレビューのサーバを立ち上げています（" .. root .. "）", vim.log.levels.INFO) end
    end, d.slow_ms)
    d.run(p.ensure, root, function(code, out, err)
      done = true
      pending[path] = nil
      local base = code == 0 and last_url(out) or nil
      if not base then
        local why = vim.trim(err) ~= "" and vim.trim(err) or ("終了コード " .. code .. "・URL が出ませんでした")
        return d.notify("mdview: " .. p.name .. " のプレビューのサーバを立てられません: " .. why, vim.log.levels.WARN)
      end
      tabs.open(path, base .. p.path(path), function(why)
        if why then return d.notify("mdview: " .. why, vim.log.levels.WARN) end
        d.follow()
      end)
    end)
  end)
  return "toggled"
end

--- テスト用
function M._reset()
  pending = {}
end

return M
