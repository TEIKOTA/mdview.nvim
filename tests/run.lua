-- 素の Lua のテストランナー（plenary 等に頼らない）。
--   nvim --headless --clean -l tests/run.lua [ファイル名の一部]
local root = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h")
vim.opt.rtp:prepend(root)
package.path = root .. "/tests/?.lua;" .. package.path

local T = { root = root, list = {} }
_G.T = T

function T.test(name, fn)
  T.list[#T.list + 1] = { name = (T.file or "?") .. ": " .. name, fn = fn }
end

function T.eq(actual, expected, msg)
  if not vim.deep_equal(actual, expected) then
    error((msg and (msg .. "\n") or "") .. "expected: " .. vim.inspect(expected) .. "\n  actual: " .. vim.inspect(actual), 2)
  end
end

function T.ok(v, msg)
  if not v then error(msg or "expected truthy", 2) end
end

--- 前提が無くて確かめられない時に呼ぶ（pass に数えず skip として数える）
local SKIP = {}
function T.skip(reason)
  error({ [SKIP] = true, reason = reason }, 0)
end

--- 条件が満たされるまで待つ（イベントループを回す）
function T.wait(ms, cond)
  return vim.wait(ms, cond, 5)
end

local filter = _G.arg and _G.arg[1]
local files = vim.fn.glob(root .. "/tests/*_test.lua", false, true)
table.sort(files)
for _, f in ipairs(files) do
  if not filter or f:find(filter, 1, true) then
    T.file = vim.fn.fnamemodify(f, ":t:r")
    dofile(f)
  end
end

local pass, fail, skip = 0, 0, 0
for _, t in ipairs(T.list) do
  local ok, err = xpcall(t.fn, function(e)
    if type(e) == "table" and e[SKIP] then return e end
    return debug.traceback(e)
  end)
  if not ok and type(err) == "table" and err[SKIP] then
    skip = skip + 1
    io.write("SKIP ", t.name, "（", err.reason, "）\n")
  elseif ok then
    pass = pass + 1
    io.write("ok   ", t.name, "\n")
  else
    fail = fail + 1
    io.write("FAIL ", t.name, "\n", err, "\n")
  end
  -- テストの間で窓と buffer を片付ける
  pcall(vim.cmd, "silent! only | silent! enew!")
end
io.write(string.format("\n%d passed, %d failed, %d skipped\n", pass, fail, skip))
os.exit(fail == 0 and 0 or 1)
