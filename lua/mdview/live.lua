--- 更新の契機。
---
---   InsertLeave           … すぐ更新する
---   TextChanged（通常）   … debounce_ms 待ってまとめて 1 回
---   挿入中                … 文字の入力（TextChangedI）もカーソル移動（CursorMovedI）も
---                          idle_ms 無かったら更新する。打っている間は何もしない
---
--- 更新そのものは同期で走るので、「打鍵の邪魔をしない」は「打っている最中に走らせない」で守る。
--- 中身が変わっていなければ（changedtick が同じ）更新しない。

local M = {}

local uv = vim.uv or vim.loop

---@class mdview.Live
---@field buf integer
---@field group integer
---@field timer uv.uv_timer_t
---@field on_update fun(reason: string)
local Live = {}
Live.__index = Live

--- buf に契機を付ける。
---@param buf integer
---@param on_update fun(reason: string) 更新する時に呼ぶ（reason は "insert_leave" / "debounce" / "idle"）
---@param opts { debounce_ms: integer, idle_ms: integer, on_cursor?: fun() }
---@return mdview.Live
function M.attach(buf, on_update, opts)
  local self = setmetatable({
    buf = buf,
    on_update = on_update,
    opts = opts,
    timer = uv.new_timer(),
    pending = nil,
  }, Live)
  self.group = vim.api.nvim_create_augroup("mdview_live_" .. buf, { clear = true })
  local function au(ev, fn)
    vim.api.nvim_create_autocmd(ev, { group = self.group, buffer = buf, callback = fn })
  end
  au("InsertLeave", function()
    self:fire "insert_leave"
  end)
  au("TextChanged", function()
    self:arm(self.opts.debounce_ms, "debounce")
  end)
  au({ "TextChangedI", "TextChangedP" }, function()
    self:arm(self.opts.idle_ms, "idle")
  end)
  au("CursorMovedI", function()
    -- 操作が続いている間は待ち直す（予約が無ければ何もしない）
    if self.pending == "idle" then self:arm(self.opts.idle_ms, "idle") end
  end)
  if opts.on_cursor then au("CursorMoved", opts.on_cursor) end
  return self
end

--- ms 後に更新を予約する。既に予約があれば取り消して待ち直す。
function Live:arm(ms, reason)
  self.pending = reason
  self.timer:stop()
  self.timer:start(
    ms,
    0,
    vim.schedule_wrap(function()
      if self.pending == reason then self:fire(reason) end
    end)
  )
end

--- いますぐ更新する（予約は取り消す）
function Live:fire(reason)
  self.timer:stop()
  self.pending = nil
  if vim.api.nvim_buf_is_valid(self.buf) then self.on_update(reason) end
end

function Live:detach()
  pcall(vim.api.nvim_del_augroup_by_id, self.group)
  if self.timer then
    self.timer:stop()
    if not self.timer:is_closing() then self.timer:close() end
  end
end

return M
