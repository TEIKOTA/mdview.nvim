-- 浮き窓との重なりの判定と置き直しの時間を測る。
--   nvim --headless --clean -l bench/occlusion_bench.lua
local root = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h")
vim.opt.rtp:prepend(root)
vim.o.columns, vim.o.lines = 200, 50
local media = require "mdview.media"
local image = require "mdview.image"
require("mdview").setup {}
image._set_kitty(true)
image._writer = function() end
local api = vim.api
local lines = {}
for i = 1, 400 do
  lines[i] = ""
end
api.nvim_buf_set_lines(0, 0, -1, false, lines)
local function png(path)
  local f = assert(io.open(path, "wb"))
  f:write("\137PNG\r\n\26\n\0\0\0\13IHDR\0\0\0\80\0\0\0\64" .. string.rep("\0", 8))
  f:close()
end
local images = {}
for i = 1, 20 do
  local p = vim.fn.tempname() .. ".png"
  png(p)
  local e = media.resolve(p, nil, function() end)
  vim.wait(500, function()
    return e.state ~= "loading"
  end)
  images[#images + 1] = { row = (i - 1) * 2, col = 0, rows = 2, cols = 10, key = e.key }
end
local placer = media.new_placer()
placer:place(api.nvim_get_current_win(), images)
local function bench(label, nfloat)
  local wins = {}
  for i = 1, nfloat do
    wins[i] = api.nvim_open_win(api.nvim_create_buf(false, true), false, { relative = "editor", row = i * 3, col = 5, width = 30, height = 2, border = "rounded" })
  end
  local xs = {}
  for _ = 1, 200 do
    local t = vim.uv.hrtime()
    media.refresh()
    xs[#xs + 1] = (vim.uv.hrtime() - t) / 1e6
  end
  table.sort(xs)
  io.write(string.format("%s: 置き直し 1 回 中央値 %.3f / p95 %.3f / 最大 %.3f ms\n", label, xs[100], xs[190], xs[200]))
  -- 浮き窓がある間の確かめ（POLL_MS ごと。変化が無い時）
  local ys = {}
  for _ = 1, 200 do
    local t = vim.uv.hrtime()
    media.poll()
    ys[#ys + 1] = (vim.uv.hrtime() - t) / 1e6
  end
  table.sort(ys)
  io.write(string.format("%s: 確かめ 1 回（変化なし） 中央値 %.3f / p95 %.3f / 最大 %.3f ms\n", label, ys[100], ys[190], ys[200]))
  for _, w in ipairs(wins) do
    api.nvim_win_close(w, true)
  end
end
bench("画像 20 枚（見えるのは 20 枚）・浮き窓 0", 0)
bench("画像 20 枚・浮き窓 5（telescope 相当）", 5)
bench("画像 20 枚・浮き窓 20", 20)
os.exit(0)
