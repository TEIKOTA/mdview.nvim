NVIM ?= nvim

.PHONY: test bench startup

# テスト一式（nvim --headless で素の Lua のランナーを回す）
# キャッシュ（画像の変換・コマ）は ~/.cache/nvim を汚さないよう一時の場所に置く
CACHE ?= $(or $(TMPDIR),/tmp)/mdview-cache

test:
	XDG_CACHE_HOME=$(CACHE) $(NVIM) --headless --clean -l tests/run.lua $(FILTER)

# 更新 1 回の時間を測る（docs/DESIGN.md の計測）。BUDOUX に budoux.lua の場所を渡すと文節つきで測る
bench:
	XDG_CACHE_HOME=$(CACHE) BUDOUX=$(BUDOUX) $(NVIM) --headless --clean -l bench/bench.lua $(ARTICLE)

# 起動時間の増分（plugin/ を読む分）
startup:
	sh bench/startup.sh
