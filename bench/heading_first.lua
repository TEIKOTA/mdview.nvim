-- 見出しの画像の描画時間を測る（README の見出しの節の根拠）。
--   XDG_CACHE_HOME=<空の場所> nvim --headless --clean -l bench/heading_first.lua
-- 1) 道具のビルド（swiftc、初回だけ） 2) 見出し 1 個の初回描画 3) 15 個をまとめて
-- 4) ディスクのキャッシュから（nvim を開き直した相当） 5) メモリの覚えから
local root = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h")
vim.opt.rtp:prepend(root)
local image = require "mdview.image"
local heading = require "mdview.heading"
require("mdview").setup { image = { cell_size = { w = 16, h = 34 } } }
image._set_kitty(true)

local function now()
  return vim.uv.hrtime() / 1e6
end
local function wait_ready(entries)
  vim.wait(120000, function()
    for _, e in ipairs(entries) do
      if e.state == "loading" then return false end
    end
    return true
  end, 1)
end

local t = now()
local built
heading.ensure_binary(function(p)
  built = p
end)
vim.wait(120000, function()
  return built ~= nil
end, 5)
local build_ms = now() - t

local function one(text)
  local t0 = now()
  local e = heading.request(1, text, 40, 2)
  wait_ready { e }
  return now() - t0, e.state
end

local first, st = one "見出し 1（いちばん大きい）"
local singles = {}
for i = 1, 10 do
  singles[i] = one("別の見出し " .. i)
end
table.sort(singles)

local t1 = now()
local batch = {}
for i = 1, 15 do
  batch[i] = heading.request(2, "まとめて描く見出し " .. i, 40, 2)
end
wait_ready(batch)
local batch_ms = now() - t1

heading._reset()
local t2 = now()
local e = heading.request(1, "見出し 1（いちばん大きい）", 40, 2)
local disk_ms, disk_state = now() - t2, e.state
local t3 = now()
for _ = 1, 1000 do
  heading.request(1, "見出し 1（いちばん大きい）", 40, 2)
end
local mem_ms = (now() - t3) / 1000

io.write(string.format("道具のビルド（初回だけ）: %.0f ms\n", build_ms))
io.write(string.format("見出し 1 個の初回描画（ビルド済み、道具の初回起動込み）: %.1f ms (%s)\n", first, st))
io.write(string.format("見出し 1 個ずつ（10 回）: 中央値 %.1f / 最大 %.1f ms\n", singles[5], singles[10]))
io.write(string.format("15 個をまとめて 1 回で: %.1f ms\n", batch_ms))
io.write(string.format("ディスクのキャッシュから: %.3f ms (%s)\n", disk_ms, disk_state))
io.write(string.format("メモリの覚えから: %.4f ms\n", mem_ms))
os.exit(0)
