local image = require "mdview.image"
local media = require "mdview.media"
local test, eq, ok = T.test, T.eq, T.ok
local api = vim.api

local QIITA = "https://qiita-image-store.s3.ap-northeast-1.amazonaws.com/0/123456/abcd-ef01.png"

test("画像のキャッシュの鍵: URL ごとに決まり、拡張子を保つ", function()
  local k = image.cache_key(QIITA)
  eq(k, vim.fn.sha256(QIITA):sub(1, 16) .. ".png")
  eq(image.cache_key(QIITA), k, "同じ URL なら同じ鍵")
  ok(image.cache_key(QIITA .. "?v=2") ~= k, "違う URL なら違う鍵")
  eq(image.cache_key("https://x.example/a.JPG?w=100"):match "%.(%w+)$", "jpg", "? 以降は拡張子に含めない")
  eq(image.cache_key("https://x.example/photo"):match "%.(%w+)$", "img")
  eq(image.url_cache_path(QIITA), vim.fn.stdpath "cache" .. "/mdview/images/" .. k)
end)

local function write_png(path, w, h)
  -- 大きさを読むのは IHDR だけなので頭 24 バイトで足りる
  local function be32(n)
    return string.char(bit.band(bit.rshift(n, 24), 255), bit.band(bit.rshift(n, 16), 255), bit.band(bit.rshift(n, 8), 255), bit.band(n, 255))
  end
  local f = assert(io.open(path, "wb"))
  f:write("\137PNG\r\n\26\n" .. be32(13) .. "IHDR" .. be32(w) .. be32(h) .. string.rep("\0", 8))
  f:close()
end

test("PNG / GIF の頭から大きさを読む", function()
  local p = vim.fn.tempname() .. ".png"
  write_png(p, 640, 480)
  eq({ image.image_dimensions(p) }, { 640, 480 })
  local g = vim.fn.tempname() .. ".gif"
  local f = assert(io.open(g, "wb"))
  f:write "GIF89a\x40\x01\xf0\x00"
  f:close()
  eq({ image.image_dimensions(g) }, { 320, 240 })
end)

test("JPEG の変換は、上限より小さければ拡大しない", function()
  if vim.fn.has "mac" == 0 then T.skip "macOS でない" end
  local j = vim.fn.tempname() .. ".jpg"
  local f = assert(io.open(j, "wb"))
  -- SOF0 だけの最小の頭（高さ 800, 幅 1200）
  f:write "\xFF\xD8\xFF\xC0\x00\x11\x08\x03\x20\x04\xB0\x03\x01\x22\x00\x02\x11\x01\x03\x11\x01"
  f:close()
  eq({ image.image_dimensions(j) }, { 1200, 800 })
  local cmd = image.convert_cmd(j, "/o.png")
  ok(not vim.tbl_contains(cmd, "-Z"), vim.inspect(cmd))
end)

test("動画とアニメ GIF は ffmpeg のコマ分けの命令を組む", function()
  local cmd = image.frame_extract_cmd("/a.mp4", "/d", 5, 300)
  eq(cmd[1], "ffmpeg")
  ok(vim.tbl_contains(cmd, "/d/frame_%04d.png"))
  ok(not vim.tbl_contains(cmd, "-vsync"))
  ok(image.is_video_file "/x/clip.MP4")
end)

local function capture()
  local out = {}
  image._writer = function(data)
    out[#out + 1] = data
  end
  return out
end

test("一度送った画像は再送しない", function()
  local out = capture()
  local id = image.new_id()
  image.transmit(id, "/tmp/a.png")
  image.transmit(id, "/tmp/a.png")
  local sends = 0
  for _, d in ipairs(out) do
    if d:find("a=t,", 1, true) then sends = sends + 1 end
  end
  eq(sends, 1)
end)

test("置き直しは同じ i= と p= の a=p だけを送る（位置だけ動かす）", function()
  local out = capture()
  vim.cmd "silent! only | enew!"
  local buf = api.nvim_get_current_buf()
  local lines = {}
  for i = 1, 100 do
    lines[i] = tostring(i)
  end
  api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  local win = api.nvim_get_current_win()
  ok(image.put(7, 3, win, 2, 0, 10, 4, 80, 64))
  local msg = out[#out]
  ok(msg:find("a=p,i=7,p=3,c=10,r=4,C=1", 1, true), msg)
  ok(not msg:find("a=t", 1, true) and not msg:find("a=T", 1, true), "再送している: " .. msg)
  -- 上にはみ出したら上を切り取る
  vim.fn.winrestview { topline = 5 }
  eq(image.put(7, 3, win, 2, 0, 10, 4, 80, 64), true)
  ok(out[#out]:find("r=2,x=0,y=32,w=80,h=32", 1, true), out[#out])
  -- 見えなければ置かない
  eq(image.put(7, 3, win, 0, 0, 10, 2, 80, 64), false)
end)

test("Placer: 見えなくなった画像の置き場所を消し、画像そのものは端末に残す", function()
  local out = capture()
  image._set_kitty(true)
  require("mdview.config").setup {}
  vim.cmd "silent! only | enew!"
  local buf = api.nvim_get_current_buf()
  local lines = {}
  for i = 1, 200 do
    lines[i] = ""
  end
  api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  local win = api.nvim_get_current_win()
  local p = vim.fn.tempname() .. ".png"
  write_png(p, 80, 64)
  media._reset()
  local entry = media.resolve(p, nil, function() end)
  T.wait(500, function()
    return entry.state ~= "loading"
  end)
  eq(entry.state, "ready")
  local placer = media.new_placer()
  local images = { { row = 1, col = 0, rows = 4, cols = 10, key = entry.key } }
  placer:place(win, images)
  local all = table.concat(out)
  ok(all:find("a=t,f=100,t=f,i=" .. entry.id, 1, true), "初回は送る")
  ok(all:find("a=p,i=" .. entry.id .. ",p=" .. (placer.pid_base + 1), 1, true), "置く")
  out = capture()
  placer:place(win, images)
  ok(not table.concat(out):find("a=t", 1, true), "2 回目は送らない")
  out = capture()
  vim.fn.winrestview { topline = 100 }
  placer:place(win, images)
  local s = table.concat(out)
  ok(s:find("a=d,d=i,i=" .. entry.id .. ",p=" .. (placer.pid_base + 1), 1, true), "見えなくなったら消す: " .. s)
  ok(not s:find("d=I", 1, true) and not s:find("d=A", 1, true), "画像そのものは消さない")
  -- 見えない画像は送らない
  local far_entry = media.resolve(vim.fn.tempname() .. ".png", nil, function() end)
  local p2 = vim.fn.tempname() .. ".png"
  write_png(p2, 80, 64)
  local e2 = media.resolve(p2, nil, function() end)
  T.wait(500, function()
    return e2.state ~= "loading"
  end)
  local tmp_out = capture()
  placer:place(win, { images[1], { row = 1, col = 0, rows = 4, cols = 10, key = e2.key } })
  ok(not table.concat(tmp_out):find("i=" .. e2.id, 1, true), "見えない画像を送った")
  ok(far_entry.state == "error")
  -- 別のタブに移ったら置かずに消す
  vim.fn.winrestview { topline = 1 }
  placer:place(win, images)
  vim.cmd "tabnew"
  out = capture()
  placer:place(win, images)
  local t = table.concat(out)
  ok(not t:find("a=p", 1, true), "別のタブの上に置いた: " .. t)
  ok(t:find("a=d,d=i,i=" .. entry.id, 1, true), "置いていた分を消す")
  vim.cmd "tabclose"
  placer:forget()
  image._set_kitty(false)
end)
