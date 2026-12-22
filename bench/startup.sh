#!/bin/sh
# 起動時間の増分を測る: plugin/mdview.lua を読む時間（--startuptime の sourcing の行）と、
# 起動全体の時間を、入れない場合と比べる。各 20 回の中央値。
set -eu
ROOT=$(cd "$(dirname "$0")/.." && pwd)
TMP=${TMPDIR:-/tmp}/mdview-startup.$$
mkdir -p "$TMP"
N=${N:-20}
median() { sort -n | awk '{a[NR]=$1} END {print a[int((NR+1)/2)]}'; }
for i in $(seq "$N"); do
  nvim --clean --headless --startuptime "$TMP/base.$i" -c q
  nvim --clean --headless --cmd "set rtp^=$ROOT" --startuptime "$TMP/with.$i" -c q
done
total() { for f in "$@"; do grep 'NVIM STARTED' "$f" | awk '{print $1}'; done | median; }
plugin() { for f in "$@"; do grep '/plugin/mdview.lua' "$f" | awk '{gsub(":","",$3); print $3}'; done | median; }
echo "起動全体（中央値, ms）: 入れない $(total "$TMP"/base.*) / rtp に入れる $(total "$TMP"/with.*)"
echo "plugin/mdview.lua を読む時間（self, 中央値, ms）: $(plugin "$TMP"/with.*)"
echo "（lazy.nvim の keys で遅延読み込みする場合、起動時には plugin/ も読まれないので増分は 0）"
rm -r "$TMP"
