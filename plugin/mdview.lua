-- 起動を遅くしないため、ここではコマンドとキーを決めるだけ。本体（lua/mdview/）は
-- 呼ばれた時に初めて require する。ここに require を足すとテスト（tests/plugin_test.lua）が落ちる。
if vim.g.loaded_mdview then return end
vim.g.loaded_mdview = 1

vim.api.nvim_create_user_command("MdView", function()
  require("mdview").preview()
end, { desc = "mdview: md だけ ⇔ プレビューだけ" })

vim.api.nvim_create_user_command("MdViewSplit", function()
  require("mdview").split()
end, { desc = "mdview: md だけ ⇔ 横並び" })

vim.api.nvim_create_user_command("MdViewBrowser", function()
  require("mdview").browser()
end, { desc = "mdview: 仕上げの確認をブラウザで開く" })

vim.api.nvim_create_user_command("MdViewImage", function()
  require("mdview").image()
end, { desc = "mdview: 画像を選んで md に入れる" })

vim.keymap.set("n", "<Plug>(mdview-toggle)", function()
  require("mdview").preview()
end, { desc = "mdview: md だけ ⇔ プレビューだけ" })
vim.keymap.set("n", "<Plug>(mdview-split)", function()
  require("mdview").split()
end, { desc = "mdview: md だけ ⇔ 横並び" })
vim.keymap.set("n", "<Plug>(mdview-browser)", function()
  require("mdview").browser()
end, { desc = "mdview: ブラウザで開く" })

-- 画像の挿入は normal でも insert でも呼べる（insert では挿入モードに戻る）
vim.keymap.set({ "n", "i" }, "<Plug>(mdview-image)", function()
  require("mdview").image()
end, { desc = "mdview: 画像を入れる" })

if not vim.g.mdview_no_default_keys then
  if vim.fn.maparg("<leader>mp", "n") == "" then
    vim.keymap.set("n", "<leader>mp", "<Plug>(mdview-toggle)", { desc = "mdview: md だけ ⇔ プレビューだけ" })
  end
  if vim.fn.maparg("<leader>ms", "n") == "" then
    vim.keymap.set("n", "<leader>ms", "<Plug>(mdview-split)", { desc = "mdview: md だけ ⇔ 横並び" })
  end
  -- insert の既定のキーは置かない（<leader> が空白だと、打つ空白ごとに待たされるため）
  if vim.fn.maparg("<leader>mi", "n") == "" then
    vim.keymap.set("n", "<leader>mi", "<Plug>(mdview-image)", { desc = "mdview: 画像を入れる" })
  end
  if vim.fn.maparg("<leader>mb", "n") == "" then
    vim.keymap.set("n", "<leader>mb", "<Plug>(mdview-browser)", { desc = "mdview: ブラウザで開く" })
  end
end
