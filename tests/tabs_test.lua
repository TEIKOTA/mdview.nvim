local tabs = require "mdview.tabs"
local test, eq = T.test, T.eq

local ID = "A0104E66-52D0-430A-99AF-B0DA9B286C82"

--- 偽の cmux に差し替える。replies は命令の名前 → { ok, stdout, stderr }
local function fake(replies, in_cmux)
  local log = { calls = {}, system = {} }
  local state = vim.fn.tempname() .. "/tabs.json"
  tabs.deps = vim.tbl_extend("force", tabs.deps, {
    in_cmux = function()
      return in_cmux ~= false
    end,
    run = function(args, cb)
      log.calls[#log.calls + 1] = table.concat(args, " ")
      local name = args[1] == "--id-format" and args[3] .. " " .. args[4] or args[1]
      local r = replies[name] or { true, "", "" }
      cb(r[1], r[2], r[3])
    end,
    system_open = function(url)
      log.system[#log.system + 1] = url
    end,
    state_file = function()
      return state
    end,
  })
  return log
end

local function sync(fn, ...)
  local result
  local args = { ... }
  args[#args + 1] = function(...)
    result = { ... }
  end
  fn(unpack(args))
  return result
end

test("cmux なら内蔵ブラウザに開いて ID を覚え、次はその ID のタブだけを閉じる", function()
  local log = fake { ["browser open"] = { true, "OK surface=" .. ID .. " pane=X placement=split\n", "" } }
  eq(sync(tabs.open, "/a.md", "http://127.0.0.1:8890/items/show?basename=a"), {})
  eq(log.calls[1], "--id-format uuids browser open http://127.0.0.1:8890/items/show?basename=a")
  eq(tabs._load(), { ["/a.md"] = ID })
  eq(sync(tabs.close, "/a.md"), { true })
  eq(log.calls[2], "close-surface --surface " .. ID)
  eq(tabs._load(), {}, "閉じたら忘れる")
  eq(sync(tabs.close, "/a.md"), { false }, "覚えていなければ閉じない")
  eq(#log.calls, 2)
end)

test("覚えた ID は、ファイルに残る（nvim を開き直しても閉じられる）", function()
  fake { ["browser open"] = { true, "OK surface=" .. ID .. "\n", "" } }
  sync(tabs.open, "/a.md", "http://x/a")
  local fd = assert(io.open(tabs.deps.state_file()))
  eq(vim.json.decode(fd:read "*a"), { ["/a.md"] = ID })
  fd:close()
end)

test("ID のタブが既に無ければ（手で閉じた等）、失敗とせず閉じていないと返す", function()
  for _, err in ipairs { "Error: not_found: サーフェスが見つかりません", "Error: Surface not found: " .. ID } do
    fake {
      ["browser open"] = { true, "OK surface=" .. ID, "" },
      ["close-surface"] = { false, "", err },
    }
    sync(tabs.open, "/a.md", "http://x/a")
    eq(sync(tabs.close, "/a.md"), { false }, err)
    eq(tabs._load(), {}, "忘れる")
  end
end)

test("閉じる時の思わぬ失敗は理由を返す", function()
  fake {
    ["browser open"] = { true, "OK surface=" .. ID, "" },
    ["close-surface"] = { false, "", "Error: socket に繋がらない\n" },
  }
  sync(tabs.open, "/a.md", "http://x/a")
  eq(sync(tabs.close, "/a.md"), { false, "Error: socket に繋がらない" })
end)

test("cmux で開けなければ、ふつうに開いて理由を返す。ID が読めなければ覚えずに知らせる", function()
  local log = fake { ["browser open"] = { false, "", "Error: socket\n" } }
  local r = sync(tabs.open, "/a.md", "http://x/a")
  T.ok(r[1]:find("Error: socket", 1, true), r[1])
  eq(log.system, { "http://x/a" })
  eq(tabs._load(), {})
  -- cmux の出力の形が変わって ID が読めなければ、覚えずに知らせる
  fake { ["browser open"] = { true, "OK new-format\n", "" } }
  r = sync(tabs.open, "/a.md", "http://x/a")
  T.ok(r[1] and r[1]:find("ID", 1, true), vim.inspect(r))
  eq(tabs._load(), {})
end)

test("cmux の外では、ふつうに開くだけで閉じない（cmux で覚えた ID が残っていても cmux を呼ばない）", function()
  local log = fake({ ["browser open"] = { true, "OK surface=" .. ID, "" } })
  sync(tabs.open, "/a.md", "http://x/a")
  local state = tabs.deps.state_file()
  log = fake({}, false)
  tabs.deps.state_file = function()
    return state
  end
  eq(sync(tabs.open, "/b.md", "http://x/b"), {})
  eq(log.system, { "http://x/b" })
  eq(sync(tabs.close, "/a.md"), { false })
  eq(log.calls, {})
end)

test("覚えたタブのページで JS を走らせる。タブが既に無ければ忘れ、覚えていなければ cmux を呼ばない", function()
  local log = fake {
    ["browser open"] = { true, "OK surface=" .. ID, "" },
    ["browser"] = { false, "", "Error: not_found: Surface not found" },
  }
  sync(tabs.open, "/a.md", "http://x/a")
  eq(tabs.has "/a.md", true)
  eq(sync(tabs.eval, "/a.md", "scrollTo(0, 1)"), { false })
  eq(log.calls[2], "browser --surface " .. ID .. " eval --script scrollTo(0, 1)")
  eq(tabs.has "/a.md", false, "忘れる")
  eq(sync(tabs.eval, "/a.md", "x"), { false })
  eq(#log.calls, 2)
end)
