local live = require "mdview.live"
local test, eq = T.test, T.eq
local api = vim.api

local function setup(opts)
  local buf = api.nvim_create_buf(false, true)
  local calls = {}
  local l = live.attach(buf, function(reason)
    calls[#calls + 1] = reason
  end, opts or { debounce_ms = 30, idle_ms = 80 })
  local function fire(ev)
    api.nvim_exec_autocmds(ev, { buffer = buf })
  end
  return l, calls, fire
end

test("通常モードの編集は debounce でまとめて 1 回", function()
  local l, calls, fire = setup()
  fire "TextChanged"
  fire "TextChanged"
  fire "TextChanged"
  eq(#calls, 0, "すぐには更新しない")
  T.wait(300, function()
    return #calls > 0
  end)
  vim.wait(60)
  eq(calls, { "debounce" })
  l:detach()
end)

test("挿入中は打ち続けている間は更新せず、idle_ms 止まったら更新する", function()
  local l, calls, fire = setup()
  for _ = 1, 5 do
    fire "TextChangedI"
    vim.wait(40) -- idle_ms(80) より短い間隔で打ち続ける
  end
  eq(#calls, 0, "打っている最中に更新した")
  T.wait(300, function()
    return #calls > 0
  end)
  eq(calls, { "idle" })
  l:detach()
end)

test("挿入中のカーソル移動も操作として待ち直す", function()
  local l, calls, fire = setup()
  fire "TextChangedI"
  for _ = 1, 4 do
    vim.wait(40)
    fire "CursorMovedI"
  end
  eq(#calls, 0, "カーソルを動かしている最中に更新した")
  T.wait(300, function()
    return #calls > 0
  end)
  eq(calls, { "idle" })
  l:detach()
end)

test("挿入を抜けたらすぐ更新し、待っていた予約は捨てる", function()
  local l, calls, fire = setup()
  fire "TextChangedI"
  fire "InsertLeave"
  eq(calls, { "insert_leave" })
  vim.wait(150)
  eq(calls, { "insert_leave" }, "予約が残って 2 回目が走った")
  l:detach()
end)

test("detach した後は何も呼ばない", function()
  local l, calls, fire = setup()
  l:detach()
  pcall(fire, "InsertLeave")
  vim.wait(50)
  eq(calls, {})
end)
