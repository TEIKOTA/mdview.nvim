# mdview.nvim

> English summary: A Neovim plugin that previews Markdown inside Neovim. The buffer you edit stays raw Markdown; a separate window shows images, GIFs, videos, large headings and Japanese-aware line wrapping, using the Kitty graphics protocol. The documentation is in Japanese.

書く画面は生の Markdown のまま、読むための表示を nvim の中の別の窓に出すプラグイン。自分用に作ったもので、macOS と Ghostty で使っている。

## 何をするか

- **画像・GIF・動画**を、本文の中にそのまま出す。
- **見出し**を大きく見せる（h1〜h3）。
- **日本語**を、禁則と文節の切れ目に合わせて折り返す。
- 書いている md のカーソルに、プレビューが自動で付いてくる。
- 画像を一覧から選んで、md に入れられる。

設計と計測は [docs/DESIGN.md](docs/DESIGN.md) にある。[delphinus/md-render.nvim](https://github.com/delphinus/md-render.nvim)（MIT）を参考にした。

## 見本

左が書いている md、右がプレビュー（`<leader>ms`）。

![nvim の横並び表示。左は生の Markdown、右は見出し・画像・表を組んだプレビュー](docs/images/readme/split.png)

見本の文章と画像はこのプラグインのために作ったもの（[`docs/images/readme/`](docs/images/readme/)）。

## 必要なもの

- Neovim 0.12（ほかの版は確かめていない）
- 画像を出すには、Kitty Graphics Protocol に対応した端末（確かめたのは Ghostty だけ）
- GIF・動画には `ffmpeg`、見出しを大きく出すには `swiftc`（Xcode Command Line Tools）。無ければその表示だけ省く
- あれば使うもの: [budoux.lua](https://github.com/delphinus/budoux.lua)（文節での折り返し）、telescope.nvim（画像を選ぶ一覧）

## 使い方

- `<leader>mp`（`:MdView`）— md だけ ⇔ プレビューだけ（md の窓にプレビューを出す）。
- `<leader>ms`（`:MdViewSplit`）— md だけ ⇔ 横並び（右にプレビュー。md のカーソルの段落へ自動でスクロール）。
- 規則は 1 つ: 押したキーの表示に今いれば md だけに戻り、いなければその表示へ移る
  （横並びの時に `mp` → プレビューだけ、プレビューだけの時に `ms` → 横並び）。プレビューの窓の中で押しても同じ。
- `<leader>mb`（`:MdViewBrowser`）— 仕上げの確認をブラウザで開く。もう一度押すと、そのとき開いたタブを閉じる。
  md が `<root>/qiita/public/*.md` で `<root>/scripts/qiita-preview.mjs` があれば、`<root>` で `node scripts/qiita-preview.mjs ensure` を走らせ
  （サーバが無ければ立てる。nvim から切り離して動くので、nvim を閉じても止まらない。止めるのはその script の `stop`）、
  出た URL の記事のページ（`/items/show?basename=<ファイル名から .md を除いたもの>`）を開く。
  cmux の端末では cmux の内蔵ブラウザに開き、cmux が返すタブの ID を覚えて、次に押した時はそのタブだけを閉じる
  （ID は `stdpath("state")/mdview/browser-tabs.json` に残すので nvim を開き直しても閉じられる。タブを手で閉じていれば開き直す）。
  cmux の外では開くだけ。
  開いたページは nvim のスクロールに付いて動く（窓の一番上の行を、ページの一番上に出す。プレビューの窓からでもよい）。
  ページの要素に付いた元の行番号（`data-sourcepos`）で場所を引き、合わせた後 3 秒は画像の読み込みでずれても合わせ直す。
  動き続けている間も 30ms ごとに送り、ページの側は目標へ毎フレーム近づけるので、押しっぱなしでもなめらかに流れる
  （`smoothscroll` で長い行の途中から窓が始まる時は、隠れた段のぶんも小数の行で送る）。
  ページを動かすのは cmux のタブに JS を流すので、cmux の内蔵ブラウザで開いた時だけ（1 回約 17ms・nvim は待たない）。
  追従は、その nvim で `mb` で開いた時から始まる（nvim を開き直した後は、一度閉じて開き直す）。

- `<leader>mi`（`:MdViewImage`）— 画像を選んで md のカーソル位置に `![<拡張子を除いたファイル名>](<md からの相対パス>)` を入れる。
  telescope の一覧でファイル名をあいまい検索し、右のプレビュー欄にカーソルの画像を 1 枚だけ出す（telescope が無ければ `vim.ui.select`、プレビュー無し）。
  候補は md のある git repo の中の画像全部（png / jpg / jpeg / gif / webp。`.gitignore` に従い、`node_modules` は除く）。repo の外なら md のフォルダ以下。
  insert でも呼べる（`<Plug>(mdview-image)` を insert のキーに割り当てる。既定の `<leader>mi` は normal だけ。空白が leader なので insert に置くと打つ空白ごとに待たされる）。

既定のキーが要らなければ `vim.g.mdview_no_default_keys = true`（`<Plug>(mdview-toggle)`（= mp）/ `<Plug>(mdview-split)` / `<Plug>(mdview-browser)` / `<Plug>(mdview-image)` は残る）。

### 入れ方（lazy.nvim）

```lua
{
  "TEIKOTA/mdview.nvim",
  dependencies = { "delphinus/budoux.lua" }, -- 無くても動く（禁則だけで折り返す）
  keys = {
    { "<leader>mp", function() require("mdview").preview() end, desc = "mdview: md だけ ⇔ プレビューだけ" },
    { "<leader>ms", function() require("mdview").split() end, desc = "mdview: md だけ ⇔ 横並び" },
    { "<leader>mb", function() require("mdview").browser() end, desc = "mdview: ブラウザで開く" },
    { "<leader>mi", function() require("mdview").image() end, desc = "mdview: 画像を入れる" },
  },
  cmd = { "MdView", "MdViewSplit", "MdViewBrowser", "MdViewImage" },
  opts = {},
}
```

### 設定（既定値）

`require("mdview").setup { ... }` で変える。全体は `lua/mdview/config.lua`。

| 項目 | 既定 | 意味 |
| --- | --- | --- |
| `update.debounce_ms` | `100` | 通常モードで編集した後、まとめて 1 回にするために待つ時間 |
| `update.idle_ms` | `1000` | 挿入中に入力もカーソル移動も無いまま経ったら更新する時間 |
| `soft_break` | `"auto"` | 段落の中の改行。`qiita/public/` の記事はそのまま改行（Qiita と同じ）、他はつなぐ |
| `budoux` | `true` | 文節の折り返しに budoux.lua を使う（無ければ禁則だけ） |
| `max_width` | `nil` | 折り返しの幅の上限 |
| `image.enabled` | `"auto"` | 端末が Kitty Graphics Protocol に対応していそうな時だけ画像を出す |
| `image.max_rows` | `20` | 1 枚の画像に使う行数の上限 |
| `image.cell_size` | `nil` | 端末の 1 マスの画素数を取れない時の上書き（`{ w = 9, h = 18 }` 等） |
| `image.ghostty_retransmit` | `false` | Ghostty で画像が出ない時に `true`（置くたびに読ませ直す。md-render の既定） |
| `heading.image` | `true` | 見出し（h1〜h3）を画像にして大きく見せる |
| `heading.scale` | `{ 2.0, 1.6, 1.3, 1, 1, 1 }` | 段ごとの倍率。1 以下の段は文字のまま |
| `heading.font` | `"auto"` | 見出しの字の族。`"auto"` は Ghostty の `font-family`、無ければ Menlo |
| `heading.fallback_font` | `"Hiragino Sans"` | 字の族に無い字（日本語）を補う族 |
| `heading.osc66` | `false` | 予約（OSC 66 は送らない） |
| `browser.scroll_sync` | `true` | `mb` で開いたページを nvim のスクロールに付いて動かす（cmux の内蔵ブラウザの時だけ） |
| `browser.scroll_smooth_ms` | `100` | 追従でページがほぼ追いつくまでの時間（ms）。`0` なら瞬時に移る |
| `browser.extra_providers` | `nil` | ブラウザ表示の種類を足す（`{ name, match, ensure, path }`。`ensure` は root で走らせて最後の行にサーバの URL を出すコマンド、`path` は md の絶対パスから開くページのパスを返す関数） |

### 見出しの大きさ

端末の文字の大きさは変えられないので、h1〜h3 は見出しの文字を PNG に描いて画像として置く
（h1 2.0 倍・h2 1.6 倍・h3 1.3 倍。行数は倍率の切り上げで h1〜h3 とも 2 行。h4 以下は色と太字の文字のまま）。

- 字は Ghostty の設定（`~/.config/ghostty/config`）の `font-family` の Bold、日本語は Hiragino Sans W6 で補う。色は見出しの highlight group の前景色（色テーマを変えると描き直す）、背景は透明。
- 長い見出しは「プレビューの幅 ÷ 倍率」の桁数で折り返し（禁則・文節つき）、1 行ずつ画像にする。
- 描くのは `tools/heading.swift`（CoreText）。初回に `swiftc -O` でビルドして `~/.cache/nvim/mdview/bin/` に置き、以後はそれを使う。1 回の更新で足りない見出しはまとめて 1 回の起動で描く。
- 描いた PNG は `~/.cache/nvim/mdview/headings/` に置く。鍵は文字・倍率・字の族・補う族・色・1 マスの画素数・桁数・行数。同じ見出しは描き直さない。
- 描けるまで（非同期。打鍵は止めない）と、画像が使えない時（`image.enabled` が無効・非対応の端末・swiftc が無い）は、色と太字の文字で出す。
- **OSC 66（Kitty の文字の大きさ指定）は送らない**。Ghostty（1.3.2-HEAD）で `printf '\e]66;s=2;…\a'` を打つと文字ごと消えた（2026-11-19 の実測）。`heading.osc66` は将来のための名前だけで、何もしない。

### 画像・GIF・動画

- 書き方は `![alt](src)`・`<img src>`・`<video src>`。`src` は http(s) の URL か、md からの相対パス。
- URL の画像は一度だけ取って `~/.cache/nvim/mdview/images/` に置く（鍵は URL の sha256 の頭 16 桁 + 拡張子）。
- JPEG・WebP は PNG に変換して `~/.cache/nvim/mdview/converted/` に置く（macOS は sips、他は ffmpeg）。
- GIF（コマが 2 つ以上）と動画は ffmpeg で 5fps のコマに分けて `~/.cache/nvim/mdview/frames/` に置き、順に置き換えて再生する。
- 一度端末に送った画像は再送せず、更新やスクロールの時は同じ `i=`/`p=` で置き直す（位置だけ動かす）。

## テスト

```sh
make test      # nvim --headless --clean で素の Lua のテストを流す（plenary 等は要らない）
make bench     # 更新 1 回の時間（docs/DESIGN.md の計測）
make startup   # 起動時間の増分
```

## まだ対応していないもの

Qiita 記法（`:::note` など）、Mermaid、`<details>` や表の折りたたみ。

## ライセンス

MIT（`LICENSE`）。`lua/mdview/image.lua` は md-render.nvim（MIT, Copyright (c) 2026 delphinus）から写したもので、冒頭に元の表示を残している。
