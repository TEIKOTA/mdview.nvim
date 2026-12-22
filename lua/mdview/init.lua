--- mdview.nvim の入口。plugin/ のコマンド・キーから呼ばれた時に初めて読まれる。

local M = {}

local did_setup = false

local function ensure_setup()
  if did_setup then return end
  did_setup = true
  require("mdview.config").setup {}
  require("mdview.highlight").setup()
  vim.api.nvim_create_autocmd("ColorScheme", {
    group = vim.api.nvim_create_augroup("mdview_hl", { clear = true }),
    callback = function()
      require("mdview.highlight").setup()
    end,
  })
  vim.api.nvim_create_autocmd("VimLeavePre", {
    group = vim.api.nvim_create_augroup("mdview_leave", { clear = true }),
    callback = function()
      if package.loaded["mdview.image"] then require("mdview.image").delete_all() end
    end,
  })
end

--- 設定する（呼ばなくても既定値で動く）
---@param opts? table
function M.setup(opts)
  ensure_setup()
  require("mdview.config").setup(opts)
end

--- md だけ ⇔ プレビューだけ（<leader>mp。横並びの時に押すとプレビューだけへ）
function M.preview()
  ensure_setup()
  return require("mdview.view").preview()
end

--- md だけ ⇔ 横並び（<leader>ms。プレビューだけの時に押すと横並びへ）
function M.split()
  ensure_setup()
  return require("mdview.view").split()
end

--- 仕上げの確認をブラウザで開く
function M.browser()
  ensure_setup()
  local view = require "mdview.view"
  local buf = vim.api.nvim_get_current_buf()
  local st = view.get(buf)
  local src = st and st.src or buf
  local path = vim.fs.normalize(vim.api.nvim_buf_get_name(src))
  return require("mdview.browser").open(path, require("mdview.config").options.browser.providers)
end

--- 画像を選んで md のカーソル位置に入れる（telescope が無ければ vim.ui.select）
function M.image(opts)
  ensure_setup()
  local view = require "mdview.view"
  opts = opts or {}
  -- プレビューの窓から呼ばれたら、元の md に入れる
  local st = view.get(vim.api.nvim_get_current_buf())
  if st and vim.api.nvim_get_current_buf() == st.prev then
    opts.buf = st.src
    opts.win = st.src_win
    if not (opts.win and vim.api.nvim_win_is_valid(opts.win) and vim.api.nvim_win_get_buf(opts.win) == st.src) then
      vim.notify("mdview: md の窓が見えている時に呼んでください", vim.log.levels.INFO)
      return
    end
  end
  return require("mdview.picker").pick(opts)
end

--- 直近の更新にかかった時間（ms、新しい順）
function M.stats(buf)
  local st = require("mdview.view").get(buf)
  return st and st.stats or {}
end

return M
