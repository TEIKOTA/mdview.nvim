--- mb で開いたタブを、鍵（md のパス）ごとに覚えて閉じる。
---
--- cmux の端末では、cmux の内蔵ブラウザに開いて（cmux の `open` と同じ `cmux browser open`）、cmux が返すタブの ID（UUID）を覚える。
--- 閉じるのはその ID のタブだけ。URL で探さないので、タブの中でページを移っても、同じ URL の別のタブがあっても取り違えない。
--- 覚えた ID は nvim を閉じても残す（stdpath("state")/mdview/browser-tabs.json）。ID のタブが無くなっていれば（手で閉じた等）開き直す。
--- cmux の外では vim.ui.open で開くだけで、閉じない。

local M = {}

local uv = vim.uv or vim.loop

--- 差し替え口（テスト用）
M.deps = {
  in_cmux = function()
    return (vim.env.CMUX_SOCKET_PATH or "") ~= "" and vim.fn.executable "cmux" == 1
  end,
  --- cmux の CLI を呼ぶ。callback(成功したか, stdout, stderr)
  run = function(args, callback)
    vim.system(
      vim.list_extend({ "cmux" }, args),
      -- cmux の open と同じく、cmux の「外のブラウザで開く」設定に従わせる
      { text = true, timeout = 10000, env = { CMUX_RESPECT_EXTERNAL_OPEN_RULES = "1" } },
      function(res)
        vim.schedule(function()
          callback(res.code == 0, res.stdout or "", res.stderr or "")
        end)
      end
    )
  end,
  system_open = function(url)
    vim.ui.open(url)
  end,
  state_file = function()
    return vim.fn.stdpath "state" .. "/mdview/browser-tabs.json"
  end,
}

local function load()
  local fd = io.open(M.deps.state_file(), "r")
  if not fd then return {} end
  local ok, data = pcall(vim.json.decode, fd:read "*a")
  fd:close()
  return ok and type(data) == "table" and data or {}
end

local function save(data)
  local file = M.deps.state_file()
  vim.fn.mkdir(vim.fs.dirname(file), "p")
  local tmp = file .. ".tmp"
  local fd = assert(io.open(tmp, "w"))
  fd:write(vim.json.encode(data))
  fd:close()
  uv.fs_rename(tmp, file)
end

local function remember(key, id)
  local data = load()
  data[key] = id
  save(data)
end

local function forget(key)
  local data = load()
  if data[key] ~= nil then
    data[key] = nil
    save(data)
  end
end

--- key で覚えたタブがあれば閉じる。callback(閉じたか, 理由)。
--- タブが既に無いのは失敗とせず、閉じていない（false）とだけ返す。理由は cmux が思わぬ失敗をした時だけ
function M.close(key, callback)
  local id = load()[key]
  if not id or not M.deps.in_cmux() then return callback(false) end
  M.deps.run({ "close-surface", "--surface", id }, function(ok, _, err)
    forget(key)
    if ok then return callback(true) end
    local gone = err:lower():find("not[_ ]found") ~= nil or err:find("見つかりません", 1, true) ~= nil
    callback(false, not gone and vim.trim(err) or nil)
  end)
end

--- url を開き、cmux なら返ったタブの ID を key で覚える。callback(理由)（うまくいけば nil）
function M.open(key, url, callback)
  if not M.deps.in_cmux() then
    M.deps.system_open(url)
    return callback()
  end
  M.deps.run({ "--id-format", "uuids", "browser", "open", url }, function(ok, out, err)
    if not ok then
      -- cmux で開けなければ、ふつうに開く（cmux の open も同じ順で落とす）
      M.deps.system_open(url)
      return callback("内蔵ブラウザで開けないので、ふつうに開きました: " .. vim.trim(err))
    end
    -- ID が拾えなければ覚えない（次に押しても閉じられない）。cmux の出力の形が変わった時に気づけるよう知らせる
    -- （cmux の設定で外のブラウザに開いた時も、ここに来うる）
    local id = out:match "surface=(%x+%-%x+%-%x+%-%x+%-%x+)"
    if not id then return callback("開いたタブの ID が cmux の出力から読めません（次に押しても閉じられません）: " .. vim.trim(out)) end
    remember(key, id)
    callback()
  end)
end

--- key で覚えたタブがあるか（cmux の中で、ID を覚えている時だけ true）
function M.has(key)
  return M.deps.in_cmux() and load()[key] ~= nil
end

--- key で覚えたタブのページで js を走らせる。callback(走ったか)。
--- タブが既に無ければ（手で閉じた等）忘れる
function M.eval(key, js, callback)
  local id = load()[key]
  if not id or not M.deps.in_cmux() then return callback(false) end
  M.deps.run({ "browser", "--surface", id, "eval", "--script", js }, function(ok, _, err)
    if not ok and (err:lower():find("not[_ ]found") or err:find("見つかりません", 1, true)) then forget(key) end
    callback(ok)
  end)
end

--- テスト用: 覚えている ID
function M._load()
  return load()
end

return M
