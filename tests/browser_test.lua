local browser = require "mdview.browser"
local config = require "mdview.config"
local test, eq = T.test, T.eq

--- scripts/qiita-preview.mjs のある root を一時に作る
local function make_root()
  local root = vim.fn.tempname()
  vim.fn.mkdir(root .. "/scripts", "p")
  vim.fn.mkdir(root .. "/qiita/public", "p")
  vim.fn.writefile({ "" }, root .. "/scripts/qiita-preview.mjs")
  return vim.fs.normalize(root)
end

--- 偽の ensure と tabs に差し替える。log.tabs は開いているタブ（md のパス → URL）
local function fake(opts)
  opts = opts or {}
  browser._reset()
  local log = { runs = {}, opened = {}, closed = {}, notified = {}, tabs = {}, followed = 0 }
  local pending_cb
  browser.deps = vim.tbl_extend("force", browser.deps, {
    slow_ms = 10,
    run = function(cmd, cwd, cb)
      log.runs[#log.runs + 1] = { cmd = cmd, cwd = cwd }
      local function finish()
        cb(opts.code or 0, opts.out or "pnpm の前置き\nhttp://127.0.0.1:8890\n", opts.err or "")
      end
      if opts.hold then pending_cb = finish else finish() end
    end,
    tabs = function()
      return {
        close = function(key, cb)
          if log.tabs[key] then
            log.closed[#log.closed + 1] = log.tabs[key]
            log.tabs[key] = nil
            return cb(true)
          end
          cb(false, opts.close_reason)
        end,
        open = function(key, url, cb)
          log.opened[#log.opened + 1] = url
          log.tabs[key] = url
          cb(opts.open_reason)
        end,
      }
    end,
    notify = function(msg)
      log.notified[#log.notified + 1] = msg
    end,
    follow = function()
      log.followed = log.followed + 1
    end,
  })
  return log, function()
    pending_cb()
  end
end

test("qiita の記事なら root で ensure を走らせ、出た URL の記事のページを開く", function()
  config.setup {}
  local root = make_root()
  local log = fake()
  eq(browser.open(root .. "/qiita/public/a b&c.md", config.options.browser.providers), "toggled")
  eq(log.runs, { { cmd = { "node", "scripts/qiita-preview.mjs", "ensure" }, cwd = root } })
  eq(log.opened, { "http://127.0.0.1:8890/items/show?basename=a%20b%26c" })
end)

test("もう一度押すと開いたタブを閉じ（ensure は走らせない）、その次はまた開く", function()
  config.setup {}
  local md = make_root() .. "/qiita/public/a.md"
  local log = fake()
  local providers = config.options.browser.providers
  browser.open(md, providers)
  browser.open(md, providers)
  eq(#log.closed, 1)
  eq(#log.runs, 1, "閉じる時はサーバに触らない")
  browser.open(md, providers)
  eq(#log.opened, 2)
end)

test("ensure が失敗したら、理由を知らせて開かない", function()
  config.setup {}
  local md = make_root() .. "/qiita/public/a.md"
  local log = fake { code = 1, out = "", err = "qiita-preview: 取り込みに失敗した\n" }
  browser.open(md, config.options.browser.providers)
  eq(log.opened, {})
  T.ok(log.notified[#log.notified]:find("取り込みに失敗した", 1, true), log.notified[#log.notified])
end)

test("ensure が URL を出さなければ、知らせて開かない", function()
  config.setup {}
  local md = make_root() .. "/qiita/public/a.md"
  local log = fake { out = "ready\n" }
  browser.open(md, config.options.browser.providers)
  eq(log.opened, {})
  T.ok(log.notified[#log.notified]:find("URL が出ませんでした", 1, true))
end)

test("ensure を待つ間にもう一度押しても重ねない。長引けば立ち上げ中と知らせる", function()
  config.setup {}
  local md = make_root() .. "/qiita/public/a.md"
  local log, finish = fake { hold = true }
  local providers = config.options.browser.providers
  browser.open(md, providers)
  eq(browser.open(md, providers), "pending")
  T.wait(500, function()
    for _, m in ipairs(log.notified) do
      if m:find("立ち上げています", 1, true) then return true end
    end
  end)
  T.ok(vim.iter(log.notified):any(function(m)
    return m:find("立ち上げています", 1, true) ~= nil
  end), vim.inspect(log.notified))
  finish()
  eq(#log.runs, 1)
  eq(#log.opened, 1)
end)

test("タブを閉じる・内蔵ブラウザで開く時の思わぬ失敗は知らせる", function()
  config.setup {}
  local md = make_root() .. "/qiita/public/a.md"
  local log = fake { close_reason = "cmux が落ちた", open_reason = "socket" }
  browser.open(md, config.options.browser.providers)
  eq(#log.opened, 1, "閉じられなくても開く")
  T.ok(log.notified[1]:find("cmux が落ちた", 1, true))
  T.ok(log.notified[#log.notified]:find("socket", 1, true))
end)

test("scripts/qiita-preview.mjs が無い repo・対象外の md は何もしない。種類は設定で足せる", function()
  config.setup {
    browser = {
      extra_providers = {
        {
          name = "blog",
          match = function(p)
            return p:match "^(.*)/src/content/blog/[^/]+%.mdx?$"
          end,
          ensure = { "pnpm", "dev:ensure" },
          path = function()
            return "/blog/a/"
          end,
        },
      },
    },
  }
  local log = fake()
  local bare = vim.fs.normalize(vim.fn.tempname())
  eq(browser.open(bare .. "/qiita/public/a.md", config.options.browser.providers), nil)
  eq(browser.open("/x/notes.md", config.options.browser.providers), nil)
  eq(log.runs, {})
  eq(config.options.browser.providers[1].name, "qiita", "既定は残る")
  browser.open("/b/src/content/blog/a.mdx", config.options.browser.providers)
  eq(log.runs[1].cwd, "/b")
  eq(log.opened, { "http://127.0.0.1:8890/blog/a/" })
end)

test("開けたらスクロールの追従を始め、開けなかった・閉じた時は始めない", function()
  config.setup {}
  local md = make_root() .. "/qiita/public/a.md"
  local providers = config.options.browser.providers
  local log = fake()
  browser.open(md, providers)
  eq(log.followed, 1)
  browser.open(md, providers)
  eq(log.followed, 1, "閉じた時")
  log = fake { open_reason = "内蔵ブラウザで開けないので、ふつうに開きました" }
  browser.open(md, providers)
  eq(log.followed, 0)
end)
