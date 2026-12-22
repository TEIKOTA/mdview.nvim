local test, eq, ok = T.test, T.eq, T.ok

-- 別の nvim で plugin/ だけを読み、本体が require されていないことを確かめる
test("plugin/ を読んでも本体（lua/mdview/）は require されない", function()
  local script = [[
    local loaded = {}
    for name in pairs(package.loaded) do
      if name == "mdview" or name:match "^mdview%." then loaded[#loaded + 1] = name end
    end
    table.sort(loaded)
    io.stdout:write(vim.json.encode {
      loaded = loaded,
      cmd = vim.fn.exists ":MdView" == 2,
      cmd_b = vim.fn.exists ":MdViewBrowser" == 2,
      key = vim.fn.maparg("<leader>mp", "n"),
      key_i = vim.fn.maparg("<leader>mi", "n"),
      key_s = vim.fn.maparg("<leader>ms", "n"),
      cmd_s = vim.fn.exists ":MdViewSplit" == 2,
      cmd_i = vim.fn.exists ":MdViewImage" == 2,
      telescope_on_rtp = #vim.api.nvim_get_runtime_file("lua/telescope/init.lua", false) > 0,
      telescope = (function()
        -- 本体（mdview）を読んでも telescope は読まない（picker を呼んだ時だけ）
        require "mdview"
        require "mdview.view"
        local t = {}
        for name in pairs(package.loaded) do
          if name:match "^telescope" or name == "mdview.picker" then t[#t + 1] = name end
        end
        return t
      end)(),
    })
  ]]
  local f = vim.fn.tempname() .. ".lua"
  vim.fn.writefile(vim.split(script, "\n"), f)
  local lazy = vim.fn.expand "~/.local/share/nvim/lazy"
  local res = vim
    .system({
      "nvim",
      "--headless",
      "--clean",
      "--cmd",
      "set rtp^=" .. T.root,
      -- telescope があれば rtp に入れておく（入っていても読まないことを確かめる）
      "--cmd",
      "set rtp+=" .. lazy .. "/plenary.nvim," .. lazy .. "/telescope.nvim",
      "-c",
      "luafile " .. f,
      "-c",
      "qa!",
    }, { text = true })
    :wait()
  local out = vim.json.decode(res.stdout ~= "" and res.stdout or res.stderr)
  eq(out.loaded, {}, "plugin/ から require された")
  ok(out.cmd and out.cmd_b, "コマンドがある")
  eq(out.key, "<Plug>(mdview-toggle)")
  eq(out.key_i, "<Plug>(mdview-image)")
  eq(out.key_s, "<Plug>(mdview-split)")
  ok(out.cmd_s, ":MdViewSplit がある")
  ok(out.cmd_i, ":MdViewImage がある")
  eq(out.telescope, {}, "telescope を picker の外で読んだ")
end)
