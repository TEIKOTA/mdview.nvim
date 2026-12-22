#!/bin/sh
# README の見本（split.png）を撮るための画面を開く。普段の設定とは別の Ghostty のウィンドウに、sample.md を横並びで出す。
# 撮り方: ⌘⇧4 → スペース → Option を押しながらウィンドウをクリック（影なし）。終わったら :qa
cd "$(dirname "$0")" || exit 1
open -na Ghostty.app --args --window-width=132 --window-height=40 --font-size=15 \
  --quit-after-last-window-closed=true --window-save-state=never \
  "--working-directory=$PWD" "--command=/bin/zsh -lic 'nvim -n sample.md +MdViewSplit'"
