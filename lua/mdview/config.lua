--- 設定の既定値と、利用者の設定との合成。
--- ここは本体を require した時に初めて読まれる（plugin/ からは読まない）。

local M = {}

---@class mdview.Config
local defaults = {
  -- プレビューの buffer の中でも同じキーで切り替えられるようにする（plugin/ の既定のキーと同じ）。
  -- preview: md だけ ⇔ プレビューだけ、split: md だけ ⇔ 横並び
  keys = { preview = "<leader>mp", split = "<leader>ms", browser = "<leader>mb" },
  -- 更新の契機（README の決定表に計測の根拠がある。make bench で測り直せる）
  update = {
    -- 通常モードで編集した後（TextChanged）、まとめて 1 回にするために待つ時間。
    -- x や . の押しっぱなし（キーリピート 30〜50ms 間隔）を 1 回にまとめる長さ
    debounce_ms = 100,
    -- 挿入中に、文字の入力もカーソル移動も無いまま経ったら更新する時間。
    -- 更新 1 回は 10 倍の長さの記事でも p95 2ms（1 コマ 16.7ms の 1/8）なので固まりはしない。
    -- 打っている塊の途中（打鍵の間隔は平均 0.24 秒程度）では動かさない長さとして 1 秒
    idle_ms = 1000,
  },
  -- 段落の中の改行の扱い。
  --   "newline" … 改行をそのまま改行として出す（Qiita の表示と同じ）
  --   "join"    … CommonMark どおり 1 つの段落につなぐ（日本語の間は空白を入れない）
  --   "auto"    … qiita/public/ の記事なら newline、他は join
  soft_break = "auto",
  -- 折り返しの幅の上限（nil なら窓の幅いっぱい）
  max_width = nil,
  -- 文節の折り返しに delphinus/budoux.lua を使う（無ければ禁則だけで折り返す）
  budoux = true,
  image = {
    -- "auto" は端末が Kitty Graphics Protocol に対応していそうな時だけ出す
    enabled = "auto",
    -- 1 枚の画像に使う行数の上限
    max_rows = 20,
    -- 端末の 1 マスの画素数。取れない端末向けの上書き（例 { w = 9, h = 18 }）
    cell_size = nil,
    -- Ghostty で a=p（送った画像の置き直し）が効かない時の逃げ道。
    -- true にすると、置くたびにファイルを読ませ直す（md-render の既定の挙動）
    ghostty_retransmit = false,
    -- 動画・GIF のコマの速さ
    fps = 5,
    max_frames = 300,
  },
  -- 見出しを大きく見せる（文字を PNG に描いて画像として置く。画像が使えない時は色と太字の文字）
  heading = {
    image = true,
    -- 段ごとの倍率（h1..h6）。1 以下の段は文字のまま。行数は倍率の切り上げ
    scale = { 2.0, 1.6, 1.3, 1, 1, 1 },
    -- 字の族。"auto" は Ghostty の設定（~/.config/ghostty/config）の font-family、無ければ Menlo
    font = "auto",
    -- 字の族に無い字（日本語）を補う族
    fallback_font = "Hiragino Sans",
    -- 端末の文字の大きさを変える OSC 66（Kitty の text sizing）。予約だけで、まだ何も送らない。
    -- Ghostty では本文ごと消えたので既定は off（2026-11-19 の実測）
    osc66 = false,
  },
  -- <leader>mb で開く「仕上げの確認」の種類。上から順に match を試す。
  -- 増やす時は同じ形の表を足す。
  browser = {
    -- mb で開いたページを、nvim のスクロール（窓の一番上の行）に合わせて動かす（cmux の内蔵ブラウザの時だけ）
    scroll_sync = true,
    -- 追従でページがほぼ追いつくまでの時間（ms）。0 なら瞬時に移る。大きいほど、ぬるっと遅れて付いてくる
    scroll_smooth_ms = 100,
    providers = {
      {
        name = "qiita",
        -- 対象の md の絶対パスから root を返す（対象外なら nil）。
        -- プレビューのサーバは repo の scripts/qiita-preview.mjs が立てるので、それが無い repo は対象外
        match = function(path)
          local root = path:match "^(.*)/qiita/public/[^/]+%.md$"
          if root and vim.fn.filereadable(root .. "/scripts/qiita-preview.mjs") == 1 then return root end
        end,
        -- サーバが無ければ立てて（nvim から切り離して動く）、最後の行に URL を出す
        ensure = { "node", "scripts/qiita-preview.mjs", "ensure" },
        -- 開いている記事のページ（basename はファイル名から .md を除いたもの）
        path = function(path)
          local basename = path:match "([^/]+)%.md$"
          return "/items/show?basename=" .. vim.uri_encode(basename, "rfc2396")
        end,
      },
    },
  },
  -- <leader>mi の画像の一覧（telescope）
  picker = {
    -- 開いた時のモード。"normal" なら j/k ですぐ選べる（i で絞り込みの入力へ）、"insert" なら名前を打って絞る
    initial_mode = "normal",
  },
}

---@type mdview.Config
M.options = vim.deepcopy(defaults)

function M.defaults()
  return vim.deepcopy(defaults)
end

---@param opts? table
function M.setup(opts)
  opts = opts or {}
  local providers = opts.browser and opts.browser.providers
  M.options = vim.tbl_deep_extend("force", vim.deepcopy(defaults), opts)
  -- 表の配列は添字ごとに混ざってしまうので、渡された時は丸ごと置き換える。
  -- 既定（qiita）を残したまま足すなら browser.extra_providers に書く。
  if providers then M.options.browser.providers = providers end
  local extra = opts.browser and opts.browser.extra_providers
  if extra then vim.list_extend(M.options.browser.providers, extra) end
  return M.options
end

return M
