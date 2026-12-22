local view = require "mdview.view"
local test, eq, ok = T.test, T.eq, T.ok
local api = vim.api

require("mdview.wrap")._set_parser(false)
require("mdview.image")._set_kitty(false)

local function md_buf(lines)
  vim.cmd "silent! only | enew!"
  local buf = api.nvim_get_current_buf()
  api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].filetype = "markdown"
  return buf
end

test("ms は md だけ ⇔ 横並び、mp は md だけ ⇔ プレビューだけ", function()
  local buf = md_buf { "# 題", "", "本文" }
  local win = api.nvim_get_current_win()

  eq(view.split(), "split")
  local wins = api.nvim_tabpage_list_wins(0)
  eq(#wins, 2)
  local st = view.get(buf)
  eq(api.nvim_win_get_buf(st.prev_win), st.prev)
  eq(api.nvim_get_current_win(), win, "カーソルは md の窓に残る")
  eq(api.nvim_buf_get_lines(st.prev, 0, -1, false), { "題", "━━", "", "本文" })
  -- 右に開く
  ok(api.nvim_win_get_position(st.prev_win)[2] > api.nvim_win_get_position(win)[2])
  eq(view.split(), "source")
  eq(#api.nvim_tabpage_list_wins(0), 1)
  eq(api.nvim_win_get_buf(win), buf)

  eq(view.preview(), "preview")
  eq(#api.nvim_tabpage_list_wins(0), 1)
  eq(api.nvim_win_get_buf(win), st.prev)
  eq(view.preview(), "source")
  eq(api.nvim_win_get_buf(win), buf)
end)

test("横並びでプレビューの窓を閉じたら md だけに戻る", function()
  local buf = md_buf { "本文" }
  view.split()
  local st = view.get(buf)
  api.nvim_win_close(st.prev_win, true)
  T.wait(200, function()
    return st.state == "source"
  end)
  eq(st.state, "source")
  eq(view.split(), "split")
  view.split()
end)

test("横並びで md の窓を閉じたら、プレビューも閉じる", function()
  local buf = md_buf { "本文" }
  vim.cmd "vsplit" -- 最後の窓にならないよう、もう 1 つ開いておく
  local st_win = api.nvim_get_current_win()
  view.split()
  local st = view.get(buf)
  eq(st.src_win, st_win)
  local pw = st.prev_win
  api.nvim_win_close(st_win, true)
  T.wait(200, function()
    return st.state == "source"
  end)
  eq(st.state, "source")
  eq(api.nvim_win_is_valid(pw), false)
end)

test("横並びでは md のカーソルの段落へプレビューが追従する", function()
  local lines = {}
  for i = 1, 200 do
    lines[#lines + 1] = "段落" .. i
    lines[#lines + 1] = ""
  end
  local buf = md_buf(lines)
  view.split()
  local st = view.get(buf)
  api.nvim_win_set_cursor(st.src_win, { 301, 0 }) -- 段落151
  view.sync(st)
  local row = api.nvim_win_call(st.prev_win, function()
    return vim.fn.line "."
  end)
  eq(api.nvim_buf_get_lines(st.prev, row - 1, row, false)[1], "段落151")
  view.split()
end)

test("プレビューだけの時は md のカーソルの段落から見せる", function()
  local lines = {}
  for i = 1, 200 do
    lines[#lines + 1] = "段落" .. i
    lines[#lines + 1] = ""
  end
  local buf = md_buf(lines)
  api.nvim_win_set_cursor(0, { 201, 0 })
  view.preview()
  local st = view.get(buf)
  local cur = vim.fn.line "."
  eq(api.nvim_buf_get_lines(st.prev, cur - 1, cur, false)[1], "段落101")
  view.preview()
end)

--- キーを押した後、vim.schedule の予約（WinClosed の後始末など）を流してから状態を読む
local function press(lhs)
  api.nvim_feedkeys(vim.keycode(lhs), "mx", false)
  vim.wait(100)
end

test("イベントを回しながら全部の遷移を確かめる（キーで押す・プレビューの buffer の中でも押す）", function()
  vim.g.mapleader = " "
  -- plugin/ の既定のキーを使う
  vim.g.loaded_mdview = nil
  vim.cmd("source " .. T.root .. "/plugin/mdview.lua")
  local buf = md_buf { "# 題", "", "本文" }
  api.nvim_buf_set_name(buf, vim.fn.tempname() .. ".md")
  local win = api.nvim_get_current_win()
  local function state()
    return view.get(buf).state
  end
  local got = {}
  local function step(lhs)
    press(lhs)
    got[#got + 1] = lhs .. "=" .. state()
  end
  step " mp" -- source → preview
  ok(api.nvim_win_get_buf(win) ~= buf, "プレビューを出していない")
  step " mp" -- preview（プレビューの buffer の中で押す）→ source
  step " ms" -- source → split
  step " ms" -- split（md の窓で押す）→ source
  step " ms" -- source → split
  step " mp" -- split → preview
  eq(#api.nvim_tabpage_list_wins(0), 1, "横並びの窓が残った")
  step " ms" -- preview（プレビューの buffer の中で押す）→ split
  eq(#api.nvim_tabpage_list_wins(0), 2)
  -- 横並びのプレビューの窓に移って押す
  api.nvim_set_current_win(view.get(buf).prev_win)
  step " mp" -- split（プレビューの buffer の中）→ preview
  step " mp" -- preview → source
  eq(got, {
    " mp=preview",
    " mp=source",
    " ms=split",
    " ms=source",
    " ms=split",
    " mp=preview",
    " ms=split",
    " mp=preview",
    " mp=source",
  })
  eq(api.nvim_win_get_buf(api.nvim_get_current_win()), buf, "md に戻っていない")
end)

test("既定のキーが無くても、プレビューの buffer の中では config.keys の mp / ms が効く", function()
  vim.g.mapleader = " "
  pcall(vim.keymap.del, "n", "<leader>mp")
  pcall(vim.keymap.del, "n", "<leader>ms")
  require("mdview.config").setup {}
  local buf = md_buf { "本文" }
  view.preview()
  eq(api.nvim_get_current_buf(), view.get(buf).prev)
  press " ms"
  eq(view.get(buf).state, "split")
  api.nvim_set_current_win(view.get(buf).prev_win)
  press " mp"
  eq(view.get(buf).state, "preview")
  press " mp"
  eq(view.get(buf).state, "source")
end)
