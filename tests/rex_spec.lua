---@module 'luassert'

local Config = require("sidekick.config")
local Procs = require("sidekick.cli.procs")
local Rex = require("sidekick.cli.session.rex")
local State = require("sidekick.cli.state")
local Util = require("sidekick.util")

local SELF = "block:self"
-- exceeds pid_max on Linux and macOS
local PID = 5000000

---@param respond fun(args:string[]):table?
---@param ps? string[]
local function stub_rex(respond, ps)
  Util.exec = function(cmd)
    if cmd[1] == "ps" then
      return ps
    elseif cmd[1] == Rex.bin then
      local ret = respond(vim.list_slice(cmd, 2))
      if ret then
        local out = vim.json.encode(ret)
        return { out }, out
      end
    end
  end
  vim.system = function(cmd)
    return {
      wait = function()
        local ret = respond(vim.list_slice(cmd, 2))
        return { code = ret and 0 or 1, stdout = ret and vim.json.encode(ret) or "" }
      end,
    }
  end
end

---@param fields table
local function session(fields)
  return setmetatable(vim.tbl_extend("force", { rex_session = "H", rex_block = "b:agent" }, fields), Rex)
end

describe("rex session backend", function()
  local orig = {}

  before_each(function()
    orig.mux = vim.deepcopy(Config.cli.mux)
    orig.block = vim.env.REX_BLOCK
    orig.path = vim.env.PATH
    orig.exec, orig.system, orig.tools, orig.pids = Util.exec, vim.system, Config.tools, Procs.pids
    vim.env.REX_BLOCK = SELF
    vim.env.PATH = "/bin"
    Rex._home = { session_id = "H", label = "home" }
    Rex._shares = {}
  end)

  after_each(function()
    Config.cli.mux = orig.mux
    vim.env.REX_BLOCK = orig.block
    vim.env.PATH = orig.path
    Util.exec, vim.system, Config.tools, Procs.pids = orig.exec, orig.system, orig.tools, orig.pids
    Rex._home = nil
  end)

  describe("available", function()
    local cases = {
      { name = "inside rex with a rex binary", block = SELF, bin = vim.v.progpath, want = true },
      { name = "outside rex", block = nil, bin = vim.v.progpath, want = false },
      { name = "without a rex binary", block = SELF, bin = "/nonexistent/rex", want = false },
    }
    for _, case in ipairs(cases) do
      it(case.name, function()
        local bin = Rex.bin
        vim.env.REX_BLOCK = case.block
        Rex.bin = case.bin
        local ok = Rex.available()
        Rex.bin = bin
        assert.are.same(case.want, ok)
      end)
    end
  end)

  describe("cmd", function()
    local tool = { name = "claude", cmd = { "claude", "--x" }, env = { FOO = "1", BAR = false } }
    local env = { "--", "env", "-u", "BAR", "PATH=/bin", "FOO=1", "claude", "--x" }
    local base = { "--json", "--focus=false", "-s", "S", "-c", "/cwd", "--label", "sidekick:claude" }

    local cases = {
      {
        name = "window runs in a new window",
        mux = { create = "window" },
        want = vim.list_extend(vim.list_extend({ "run" }, base), env),
      },
      {
        name = "vertical split goes right of nvim",
        mux = { create = "split", split = { vertical = true, size = 0.4 } },
        want = vim.list_extend(
          vim.list_extend(vim.list_extend({ "split" }, base), { "-b", SELF, "--split", "right", "--ratio", "40" }),
          env
        ),
      },
      {
        name = "terminal is treated as split",
        mux = { create = "terminal", split = { vertical = false, size = 0.3 } },
        want = vim.list_extend(
          vim.list_extend(vim.list_extend({ "split" }, base), { "-b", SELF, "--split", "below", "--ratio", "30" }),
          env
        ),
      },
    }

    for _, case in ipairs(cases) do
      it(case.name, function()
        Config.cli.mux = vim.tbl_deep_extend("force", Config.cli.mux, case.mux)
        local s = setmetatable({ cwd = "/cwd", tool = vim.deepcopy(tool) }, Rex)
        assert.are.same(case.want, s:cmd("S"))
      end)
    end
  end)

  describe("sessions", function()
    local ps = {
      "  PID  PPID TT       ARGS",
      ("%d 1 s1 claude"):format(PID + 100),
      ("%d 1 s2 nvim"):format(PID + 200),
      ("%d %d s9 claude"):format(PID + 201, PID + 200),
      ("%d 1 s3 node wrapper.js"):format(PID + 300),
      ("%d %d s3 claude"):format(PID + 301, PID + 300),
      ("%d 1 s4 zsh"):format(PID + 400),
      ("%d %d s4 claude"):format(PID + 401, PID + 400),
      ("%d 1 s5 claude"):format(PID + 500),
    }
    local blocks = {
      { block_id = "b:direct", creator_name = "com.superlogical.terminal" },
      { block_id = "b:nvim", creator_name = "com.superlogical.terminal" },
      { block_id = "b:wrapper", creator_name = "com.superlogical.terminal" },
      { block_id = "b:suspended", creator_name = "com.superlogical.terminal" },
      { block_id = SELF, creator_name = "com.superlogical.terminal" },
      { block_id = "b:other", creator_name = "com.example.web" },
    }
    local procs = {
      ["b:direct"] = { child = { pid = PID + 100 }, foreground = { pid = PID + 100, cwd = "/a" } },
      ["b:nvim"] = { child = { pid = PID + 200 }, foreground = { pid = PID + 200, cwd = "/b" } },
      ["b:wrapper"] = { child = { pid = PID + 300 }, foreground = { pid = PID + 300, cwd = "/c" } },
      ["b:suspended"] = { child = { pid = PID + 400 }, foreground = { pid = PID + 400, cwd = "/d" } },
      [SELF] = { child = { pid = PID + 500 }, foreground = { pid = PID + 500, cwd = "/e" } },
    }

    it("finds tools only on the terminal of other terminal blocks", function()
      stub_rex(function(args)
        if args[1] == "ls" then
          return { sessions = { { session_id = "S", label = "work" } } }
        elseif args[1] == "block" and args[2] == "ls" then
          return { blocks = blocks }
        elseif args[1] == "block" and args[2] == "call" then
          return procs[args[6]]
        end
      end, ps)
      Procs.pids = function(pid)
        return { pid }
      end
      local claude = {
        name = "claude",
        is_proc = function(_, p)
          return p.cmd == "claude"
        end,
      }
      Config.tools = function()
        return { claude = claude }
      end

      local got = vim.tbl_map(function(s)
        return { id = s.id, pid = s.rex_pid, cwd = s.cwd, mux_session = s.mux_session }
      end, Rex.sessions())
      table.sort(got, function(a, b)
        return a.id < b.id
      end)

      assert.are.same({
        { id = "rex b:direct", pid = PID + 100, cwd = "/a", mux_session = "work" },
        { id = "rex b:suspended", pid = PID + 401, cwd = "/d", mux_session = "work" },
        { id = "rex b:wrapper", pid = PID + 301, cwd = "/c", mux_session = "work" },
      }, got)
    end)
  end)

  describe("anchor_ratio", function()
    ---@param layout table
    local function view(layout)
      return { windows = { { window_id = "w", layers = { { kind = "tiled", layout = layout } } } } }
    end
    ---@param share number agent's share of the window
    local function split(share)
      return {
        rect = { 0, 0, 1, 1 },
        split = {
          ratio = 1 - share,
          before = { rect = { 0, 0, 1 - share, 1 }, block_id = SELF },
          after = { rect = { 1 - share, 0, share, 1 }, block_id = "b:agent" },
        },
      }
    end
    local alone = { rect = { 0, 0, 1, 1 }, block_id = SELF }

    before_each(function()
      Config.cli.mux.split = { vertical = true, size = 0.4 }
    end)

    local cases = {
      { name = "restores the agent's share when hidden", recorded = 0.3, want = 0.7 },
      { name = "falls back to the split size when the agent filled the window", recorded = 1, want = 0.6 },
      { name = "falls back to the split size when nothing was recorded", recorded = nil, want = 0.6 },
    }
    for _, case in ipairs(cases) do
      it(case.name, function()
        Rex._shares = { ["b:agent"] = case.recorded }
        stub_rex(function(args)
          if args[1] == "api" and args[3] == "session.view" then
            return view(alone)
          end
        end)
        assert.is_true(math.abs(session({}):anchor_ratio() - case.want) < 1e-9)
      end)
    end

    it("re-applies the ratio with resize_pane after placing", function()
      Rex._shares = { ["b:agent"] = 0.3 }
      local calls = {} ---@type table[]
      stub_rex(function(args)
        if args[1] == "api" and args[3] == "session.view" then
          return view(alone)
        elseif args[1] == "api" then
          calls[#calls + 1] = { args[3], vim.json.decode(args[4]) }
        end
        return {}
      end)
      session({}):place()
      local ratio = calls[1] and calls[1][2].ratio
      assert.is_true(math.abs(ratio - 0.7) < 1e-9)
      assert.are.same({
        {
          "session.move_block",
          {
            session_id = "H",
            block_id = "b:agent",
            anchor_block_id = SELF,
            direction = "horizontal",
            ratio = ratio,
          },
        },
        {
          "session.resize_pane",
          {
            session_id = "H",
            before_block_id = SELF,
            after_block_id = "b:agent",
            direction = "horizontal",
            ratio = ratio,
          },
        },
      }, calls)
    end)

    it("records the agent's share from the server layout on hide", function()
      local calls = {} ---@type string[]
      stub_rex(function(args)
        calls[#calls + 1] = table.concat(args, " ", 1, 3)
        if args[1] == "api" and args[3] == "session.view" then
          return view(split(0.3))
        end
        return {}
      end)
      session({}):unplace()
      assert.are.same(0.3, Rex._shares["b:agent"])
      assert.are.same("api call session.detach_block", calls[#calls])
    end)
  end)

  describe("is_focused", function()
    local cases = {
      { name = "agent focused in nvim's session", session = "H", want = true },
      { name = "agent in another session", session = "F", want = false },
    }
    for _, case in ipairs(cases) do
      it(case.name, function()
        stub_rex(function(args)
          if args[1] == "api" and args[3] == "session.view" then
            return { active_window_id = "w", windows = { { window_id = "w", focused_block_id = "b:agent" } } }
          end
        end)
        assert.are.same(case.want, session({ rex_session = case.session }):is_focused())
      end)
    end
  end)

  describe("state view", function()
    local cases = {
      { name = "started rex session", session = { backend = "rex", started = true }, want = "session" },
      { name = "rex session that failed to start", session = { backend = "rex" }, want = nil },
      { name = "closed terminal", session = { backend = "terminal", id = "missing", show = true }, want = nil },
    }
    for _, case in ipairs(cases) do
      it(case.name, function()
        local s = session(case.session)
        local view = State.get_state(s).view
        assert.are.same(case.want, view and (view == s and "session" or "other") or nil)
      end)
    end
  end)
end)
