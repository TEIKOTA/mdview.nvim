-- 画像の picker の時間を測る（README の picker の節の根拠）。
--   XDG_CACHE_HOME=<空の場所> nvim --headless --clean -l bench/picker_bench.lua <md>
-- 1) 候補の列挙 2) picker を開くまで（telescope の require 込み） 3) 最初のプレビューが描けるまで
-- 4) プレビュー 1 枚の初回（縮小を作る）と 2 回目（縮小のキャッシュ）
local root = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h")
vim.opt.rtp:prepend(root)
local lazy = vim.fn.expand "~/.local/share/nvim/lazy"
vim.opt.rtp:append(lazy .. "/plenary.nvim")
vim.opt.rtp:append(lazy .. "/telescope.nvim")
vim.o.columns, vim.o.lines = 200, 50
local image = require "mdview.image"
local picker = require "mdview.picker"
require("mdview").setup {}
image._set_kitty(true)
image._writer = function() end
local md = _G.arg[1]
vim.cmd("edit " .. vim.fn.fnameescape(md))
local function now()
  return vim.uv.hrtime() / 1e6
end

local t0 = now()
local paths = picker.candidates(vim.fn.fnamemodify(md, ":p"))
local list_ms = now() - t0

local drawn
local t1 = now()
local kind = picker.pick {
  mode = "n",
  on_preview = function(pv)
    pv.on_drawn = function()
      drawn = drawn or now()
    end
  end,
}
local open_ms = now() - t1
vim.wait(10000, function()
  return drawn ~= nil
end, 1)
local first_preview_ms = drawn and (drawn - t1) or -1
vim.cmd "stopinsert"
pcall(vim.cmd, "close!")

-- 縮小の初回・2 回目（debounce を除いた素の時間）
picker._reset()
local firsts, seconds, mem = {}, {}, {}
for i, p in ipairs(paths) do
  if i > 15 then break end
  local s = now()
  local done
  picker.thumb(p, function()
    done = true
  end)
  vim.wait(10000, function()
    return done
  end, 1)
  firsts[#firsts + 1] = now() - s
end
picker._reset()
for i, p in ipairs(paths) do
  if i > 15 then break end
  local s = now()
  local done
  picker.thumb(p, function()
    done = true
  end)
  vim.wait(10000, function()
    return done
  end, 1)
  seconds[#seconds + 1] = now() - s
  s = now()
  picker.thumb(p, function() end)
  mem[#mem + 1] = now() - s
end
local function med(xs)
  table.sort(xs)
  return xs[math.ceil(#xs / 2)], xs[#xs]
end
io.write(string.format("候補 %d 枚（%s）\n", #paths, kind))
io.write(string.format("候補の列挙: %.1f ms\n", list_ms))
io.write(string.format("picker を開くまで（telescope の require 込み）: %.1f ms\n", open_ms))
io.write(string.format("開いてから最初のプレビューが描けるまで（debounce 60ms 込み）: %.1f ms\n", first_preview_ms))
io.write(string.format("プレビュー 1 枚の初回（縮小を作る、%d 枚）: 中央値 %.1f / 最大 %.1f ms\n", #firsts, med(firsts)))
io.write(string.format("2 回目（ディスクの縮小を使う）: 中央値 %.2f / 最大 %.2f ms\n", med(seconds)))
io.write(string.format("2 回目（メモリ）: 中央値 %.3f / 最大 %.3f ms\n", med(mem)))
os.exit(0)
