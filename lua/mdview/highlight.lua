--- 色の既定値。どれも default = true の link なので、色テーマや利用者の設定が勝つ。
local M = {}

local LINKS = {
  MdViewTitle = "Title",
  MdViewTag = "Special",
  MdViewH1 = "@markup.heading.1",
  MdViewH2 = "@markup.heading.2",
  MdViewH3 = "@markup.heading.3",
  MdViewH4 = "@markup.heading.4",
  MdViewH5 = "@markup.heading.5",
  MdViewH6 = "@markup.heading.6",
  MdViewBold = "@markup.strong",
  MdViewItalic = "@markup.italic",
  MdViewStrike = "@markup.strikethrough",
  MdViewCodeSpan = "@markup.raw",
  MdViewLink = "@markup.link",
  MdViewCodeBlock = "CursorLine",
  MdViewCodeLabel = "Comment",
  MdViewQuote = "Normal",
  MdViewQuoteBar = "@markup.quote",
  MdViewListMarker = "@markup.list",
  MdViewTableBorder = "Comment",
  MdViewTableHead = "@markup.heading",
  MdViewRule = "Comment",
  MdViewImagePlaceholder = "Comment",
}

function M.setup()
  for name, link in pairs(LINKS) do
    vim.api.nvim_set_hl(0, name, { link = link, default = true })
  end
end

return M
