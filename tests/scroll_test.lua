local scroll = require "mdview.scroll"
local render = require "mdview.render"
local test, eq = T.test, T.eq

--- 偽の tabs に差し替える。has は keys に入っている鍵だけ true。eval は hold なら終わりを手で呼ぶ
local function fake(keys, hold)
  scroll._reset()
  local log = { evals = {}, finish = {} }
  scroll.deps = vim.tbl_extend("force", scroll.deps, {
    interval_ms = 5,
    smooth_ms = function()
      return 0
    end,
    enabled = function()
      return true
    end,
    tabs = function()
      return {
        has = function(key)
          return keys[key] == true
        end,
        eval = function(key, js, cb)
          log.evals[#log.evals + 1] = { key = key, js = js }
          if hold then log.finish[#log.finish + 1] = function() cb(true) end else cb(true) end
        end,
      }
    end,
  })
  return log
end

--- 名前付きの md の buffer を今の窓に出す
local function md_buf(name, lines)
  local buf = vim.api.nvim_create_buf(true, false)
  vim.api.nvim_buf_set_name(buf, name)
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.api.nvim_win_set_buf(0, buf)
  return buf
end

--- 窓の一番上の行を l にする
local function top(l)
  vim.fn.winrestview { topline = l }
end

local function body(n)
  local lines = { "---", "title: t", "---" }
  for i = 1, n do
    lines[#lines + 1] = "行 " .. i
  end
  return lines
end

test("frontmatter の行数を数える（Qiita CLI の行番号は本文から数える）", function()
  eq(scroll.frontmatter_lines { "---", "title: a", "---", "本文" }, 3)
  eq(scroll.frontmatter_lines { "# 見出し", "---" }, 0)
  eq(scroll.frontmatter_lines { "---", "閉じない" }, 0)
end)

test("位置は、窓の一番上の行を本文の行に直したもの（ページの一番上に合わせる）", function()
  local name = vim.fn.tempname() .. "/a.md"
  fake { [vim.fs.normalize(name)] = true }
  md_buf(name, body(30))
  top(13)
  local pos = scroll.position(0)
  eq(pos.key, vim.fs.normalize(name))
  eq(pos.line, 10)
  eq(pos.total, 30)
  eq(pos.ratio, 0)
  vim.api.nvim_win_set_cursor(0, { 20, 0 })
  eq(scroll.position(0).line, 10, "カーソルを動かすだけ（窓がスクロールしない）なら変わらない")
end)

test("mb で開いたタブが無い md や、md でない buffer では位置を返さない", function()
  fake {}
  md_buf(vim.fn.tempname() .. "/b.md", body(3))
  eq(scroll.position(0), nil)
  local name = vim.fn.tempname() .. "/c.txt"
  fake { [vim.fs.normalize(name)] = true }
  md_buf(name, { "x" })
  eq(scroll.position(0), nil)
end)

test("走っている間の動きはまとめ、終わってから最後の位置だけを送る。同じ位置は送り直さない", function()
  local name = vim.fn.tempname() .. "/d.md"
  local log = fake({ [vim.fs.normalize(name)] = true }, true)
  md_buf(name, body(50))
  top(5)
  scroll.schedule()
  T.wait(500, function() return #log.evals == 1 end)
  eq(#log.evals, 1)
  for _, l in ipairs { 10, 20, 30 } do
    top(l)
    scroll.schedule()
    vim.wait(20)
  end
  eq(#log.evals, 1, "走っている間は送らない")
  log.finish[1]()
  eq(#log.evals, 2, "終わったら最後の 1 回だけ")
  T.ok(log.evals[2].js:find("L: 27.000,", 1, true), log.evals[2].js:sub(1, 80))
  log.finish[2]()
  scroll.schedule()
  vim.wait(30)
  eq(#log.evals, 2, "同じ位置は送らない")
  scroll.schedule(1, true)
  T.ok(T.wait(500, function() return #log.evals == 3 end), "保存の後などは同じ位置でも送り直す")
end)

test("切ってあれば送らない", function()
  local name = vim.fn.tempname() .. "/e.md"
  local log = fake { [vim.fs.normalize(name)] = true }
  scroll.deps.enabled = function()
    return false
  end
  md_buf(name, body(5))
  scroll.schedule()
  vim.wait(30)
  eq(#log.evals, 0)
end)

test("プレビューの表示の行から、元の行へ戻せる（row_for_line の逆）", function()
  local lines = { "# 見出し", "", "一つ目の段落", "続き", "", "- a", "- b", "", "最後" }
  render.new_generation()
  local doc = render.layout(lines, { width = 40, soft_break = "newline", budoux = false })
  for _, b in ipairs(doc.blocks) do
    if b.nrows > 0 then eq(render.line_for_row(doc, render.row_for_line(doc, b.s)), b.s, "ブロック " .. b.s) end
  end
  eq(render.line_for_row(doc, 0), 1)
end)

--- ページで走らせる JS を、偽の DOM の上で node に走らせる。els は { sourcepos, top, height }
--- page.after があれば、走らせた後にその JS を走らせ（要素の位置を変えて、高さの変化を知らせる等）、最後の位置を返す
local function run_js(js, els, page)
  if vim.fn.executable "node" == 0 then T.skip "node が無い" end
  local harness = ([[
const els = %s, page = %s;
let scrolled = null, observed = null, now = 1000;
globalThis.window = globalThis;
Date.now = () => now;
globalThis.performance = { now: () => now };
const q = [];
if (page.raf) { globalThis.requestAnimationFrame = (f) => (q.push(f), q.length); globalThis.cancelAnimationFrame = () => {}; }
const frames = (k, dt) => { const ys = []; for (let i = 0; i < k; i++) { now += dt; q.splice(0).forEach((f) => f(now)); ys.push(scrolled); } return ys; };
if (page.ro) globalThis.ResizeObserver = class { constructor(cb) { observed = cb; } observe() {} };
globalThis.scrollY = 0; globalThis.innerHeight = page.ih;
globalThis.scrollTo = (x, y) => { scrolled = y; globalThis.scrollY = y; };
globalThis.document = {
  body: {},
  scrollingElement: { scrollHeight: page.sh },
  querySelectorAll: () => els.map(e => ({ getAttribute: () => e.sourcepos, getBoundingClientRect: () => ({ top: e.top - globalThis.scrollY, height: e.height }) })),
};
const n = %s;
const extra = (() => { %s })();
console.log(JSON.stringify({ y: scrolled, n, extra }));
]]):format(vim.json.encode(els), vim.json.encode(page), js, page.after or "")
  local res = vim.system({ "node", "-e", harness }, { text = true }):wait()
  assert(res.code == 0, res.stderr)
  return vim.json.decode(res.stdout)
end

local ELS = {
  { sourcepos = "1:1-1:10", top = 0, height = 50 }, -- h2
  { sourcepos = "3:1-6:20", top = 100, height = 400 }, -- 4 行の段落
  { sourcepos = "3:1-3:5", top = 100, height = 10 }, -- 段落の中の要素（行の始まりが同じなら後の＝深い方）
  { sourcepos = "10:1-10:5", top = 900, height = 50 },
}
local PAGE = { ih = 1000, sh = 5000 }

test("ページの JS: 要素の中は行数の比、要素の間は隙間の比で割り振り、窓の中の高さだけ上へずらす", function()
  -- 5 行目は段落（3〜6 行、400px）の 3 行目 → 100 + 400 * 2/4 = 300。窓の 0.1 の高さ → 300 - 100
  eq(run_js(scroll.script(5, 0.1, 20), ELS, PAGE).y, 200)
  -- 3 行目は、同じ行に始まる深い方（100px）の頭
  eq(run_js(scroll.script(3, 0, 20), ELS, PAGE).y, 100)
  -- 8 行目は段落の終わり（500px）と 10 行目（900px）の間: 500 + 400 * (8-6)/(10-6) = 700
  eq(run_js(scroll.script(8, 0, 20), ELS, PAGE).y, 700)
  -- 上へずらして負になれば 0
  eq(run_js(scroll.script(1, 0.5, 20), ELS, PAGE).y, 0)
end)

test("ページの JS: 行番号の付いた要素が無ければ、全体の行数の比で動かす", function()
  -- (5000 - 1000) * (11 - 1)/(21 - 1) = 2000
  eq(run_js(scroll.script(11, 0, 21), {}, PAGE).y, 2000)
end)

test("ページの JS: 合わせた後に画像が読み込まれて要素が下がっても、しばらくは同じ行に合わせ直す", function()
  local function after(ms)
    -- 画像が読み込まれて、段落が 1000px 下がった
    return ("els.forEach(e => { if (e.top >= 100) e.top += 1000; }); now += %d; observed && observed(); return null;"):format(ms)
  end
  local page = vim.tbl_extend("force", PAGE, { ro = true, after = after(500) })
  eq(run_js(scroll.script(5, 0, 20), ELS, page).y, 1300, "0.5 秒後は合わせ直す")
  page.after = after(5000)
  eq(run_js(scroll.script(5, 0, 20), ELS, page).y, 300, "しばらく経てば、手で動かしたのを邪魔しない")
end)

test("走っている間に来た送り直し（保存の後）は、後の動きにまとめられても落とさない", function()
  local name = vim.fn.tempname() .. "/f.md"
  local log = fake({ [vim.fs.normalize(name)] = true }, true)
  md_buf(name, body(20))
  top(5)
  scroll.schedule()
  T.wait(500, function() return #log.evals == 1 end)
  scroll.schedule(1, true)
  vim.wait(20)
  scroll.schedule()
  vim.wait(20)
  log.finish[1]()
  eq(#log.evals, 2, "同じ位置でも、保存の後なので送り直す")
end)

test("ページの JS: なめらかに動かす時は、目標へ毎フレーム近づき、途中で目標が変わっても途切れずに向きを変える", function()
  local page = vim.tbl_extend("force", PAGE, { raf = true })
  -- 5 行目の目標は 300px。100ms でほぼ追いつく
  page.after = "const a = frames(3, 16); const b = frames(20, 16); return { a, b };"
  local r = run_js(scroll.script(5, 0, 20, 100), ELS, page).extra
  T.ok(r.a[1] > 0 and r.a[1] < r.a[2] and r.a[3] < 300, vim.inspect(r.a))
  eq(r.b[#r.b], 300, "やがて目標にぴったり止まる")
  -- 途中で 8 行目（700px）へ: 戻らずに、そのまま先へ進む
  page.after = "const a = frames(3, 16); eval(" .. vim.json.encode(scroll.script(8, 0, 20, 100)) .. "); const pend = q.length; const b = frames(30, 16); return { a, b, pend };"
  r = run_js(scroll.script(5, 0, 20, 100), ELS, page).extra
  T.ok(r.b[1] > r.a[3], "途切れない: " .. vim.inspect { r.a[3], r.b[1] })
  eq(r.b[#r.b], 700)
  eq(r.pend, 1, "動きの輪は 1 つのまま（重ねて回すと速さが倍になり、端数も捨てる）")
end)

test("smoothscroll で長い行の途中から窓が始まる時は、隠れた段のぶんを小数の行で送る", function()
  local name = vim.fn.tempname() .. "/g.md"
  fake { [vim.fs.normalize(name)] = true }
  local lines = body(5)
  lines[#lines + 1] = string.rep("あ", 200)
  for i = 1, 40 do
    lines[#lines + 1] = "後 " .. i
  end
  md_buf(name, lines)
  vim.wo.wrap, vim.wo.smoothscroll = true, true
  local width = vim.api.nvim_win_get_width(0)
  local l = 9 -- 長い行
  top(l)
  eq(scroll.position(0).line, 6, "行の頭から")
  local rows = vim.api.nvim_win_text_height(0, { start_row = l - 1, end_row = l - 1 }).all
  T.ok(rows >= 3, "折り返している: " .. rows)
  vim.fn.winrestview { topline = l, skipcol = width }
  local line = scroll.position(0).line
  T.ok(math.abs(line - (6 + 1 / rows)) < 0.01, ("1 段ぶん隠れた: %s（%d 段）"):format(line, rows))
  vim.wo.wrap = false
  eq(scroll.position(0).line, 6, "折り返さなければ行の単位")
  vim.wo.smoothscroll = false
end)

test("押しっぱなしの間も、間隔ごとに送り続ける（待ってまとめると、離すまで送られない）", function()
  local name = vim.fn.tempname() .. "/h.md"
  local log = fake { [vim.fs.normalize(name)] = true }
  scroll.deps.interval_ms = 30
  md_buf(name, body(200))
  for l = 4, 60 do
    top(l)
    scroll.schedule()
    vim.wait(20) -- キーリピートの間隔
  end
  -- 57 回の動き・約 1.1 秒の間に、30ms ごとに 1 回なら 30 回前後
  T.ok(#log.evals >= 20 and #log.evals <= 45, tostring(#log.evals))
  T.wait(200, function() return false end)
  T.ok(log.evals[#log.evals].js:find("L: 57.000,", 1, true), "最後の位置で止まる")
end)

test("間隔の間に来た最後の動きは、間隔が明けたら送る", function()
  local name = vim.fn.tempname() .. "/i.md"
  local log = fake { [vim.fs.normalize(name)] = true }
  scroll.deps.interval_ms = 30
  md_buf(name, body(50))
  top(4)
  scroll.schedule()
  eq(#log.evals, 1, "最初はすぐ送る")
  top(10)
  scroll.schedule()
  eq(#log.evals, 1, "間隔の間は送らない")
  T.ok(T.wait(300, function() return #log.evals == 2 end), "間隔が明けたら送る")
  T.ok(log.evals[2].js:find("L: 7.000,", 1, true), log.evals[2].js:sub(1, 60))
end)
