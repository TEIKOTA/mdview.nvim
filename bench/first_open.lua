-- 初めて <leader>mp を押した時（本体の require・treesitter・初回の組み立て）の時間を測る。
--   nvim --headless --clean -l bench/first_open.lua <md>
local root = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h")
vim.opt.rtp:prepend(root)
vim.o.columns, vim.o.lines = 200, 50
vim.cmd("edit " .. vim.fn.fnameescape(_G.arg[1]))
vim.cmd("source " .. root .. "/plugin/mdview.lua")
local t0 = vim.uv.hrtime()
vim.cmd "MdViewSplit"
local ms = (vim.uv.hrtime() - t0) / 1e6
local n = 0
for name in pairs(package.loaded) do
  if name:match "^mdview" then n = n + 1 end
end
io.write(string.format("初回の :MdViewSplit（横並びにして組むまで）: %.2f ms（読み込んだ mdview の module %d 個）\n", ms, n))
os.exit(0)
