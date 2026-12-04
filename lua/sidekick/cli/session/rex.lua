local Config = require("sidekick.config")
local Procs = require("sidekick.cli.procs")
local Util = require("sidekick.util")

---@class sidekick.cli.muxer.Rex: sidekick.cli.Session,sidekick.cli.View
---@field rex_session string
---@field rex_block string
---@field rex_pid? integer
local M = {}
M.__index = M
M.priority = 10
M.external = true

M.bin = vim.env.REX_BIN_DIR and vim.fs.joinpath(vim.env.REX_BIN_DIR, "rex") or "rex"

function M.available()
  return vim.env.REX_BLOCK ~= nil and vim.fn.executable(M.bin) == 1
end

---@alias sidekick.rex.Session {session_id:string, label?:string}

M._home = nil ---@type sidekick.rex.Session? session containing $REX_BLOCK
M._shares = {} ---@type table<string, number> agent block -> its share of the window when last hidden

---@param out? string
local function decode(out)
  local ok, ret = pcall(vim.json.decode, out or "")
  return ok and type(ret) == "table" and ret or nil
end

---@class sidekick.rex.Opts
---@field stdin? string
---@field notify? boolean

---@param args string[]
---@param opts? sidekick.rex.Opts
---@return string? stdout
local function rex(args, opts)
  local _, out = Util.exec(vim.list_extend({ M.bin }, args), opts)
  return out
end

---@param args string[]
---@param opts? sidekick.rex.Opts
local function json(args, opts)
  return decode(rex(args, opts or { notify = false }))
end

---@param cmds string[][]
---@return (table|false)[] decoded JSON per command, false on failure
local function json_all(cmds)
  local jobs = vim.tbl_map(function(args)
    return vim.system(vim.list_extend({ M.bin }, args), { text = true })
  end, cmds)
  return vim.tbl_map(function(job)
    local res = job:wait()
    return res.code == 0 and decode(res.stdout) or false
  end, jobs)
end

---@param session string
---@param block string
---@param method string
local function block_call(session, block, method)
  return json({ "block", "call", "-s", session, "-b", block, method })
end

---@param s sidekick.rex.Session
local function session_name(s)
  return s.label or s.session_id
end

---@return sidekick.rex.Session?
local function home_session()
  if not M._home then
    local id = (json({ "whoami", "--json" }) or {}).session_id
    for _, s in ipairs((json({ "ls", "--json" }) or {}).sessions or {}) do
      if s.session_id == id then
        M._home = s
      end
    end
  end
  return M._home
end

---@return integer percent of the anchor given to the new split
local function split_pct()
  local split = Config.cli.mux.split
  local total = split.vertical and vim.o.columns or vim.o.lines
  local pct = split.size <= 1 and split.size * 100 or split.size / total * 100
  return math.floor(math.min(math.max(pct, 1), 99))
end

---@param session string
---@return string[]
function M:cmd(session)
  local split = Config.cli.mux.create ~= "window"
  local args = { split and "split" or "run", "--json", "--focus=false", "-s", session, "-c", self.cwd }
  vim.list_extend(args, { "--label", "sidekick:" .. self.tool.name })
  if split then
    vim.list_extend(args, {
      "-b",
      vim.env.REX_BLOCK,
      "--split",
      Config.cli.mux.split.vertical and "right" or "below",
      "--ratio",
      tostring(split_pct()),
    })
  end

  -- env(1) requires -u options before NAME=VALUE assignments
  local unset, set = {}, { "PATH=" .. vim.env.PATH } ---@type string[], string[]
  for key, value in pairs(self.tool.env or {}) do
    if value == false then
      vim.list_extend(unset, { "-u", key })
    else
      set[#set + 1] = ("%s=%s"):format(key, tostring(value))
    end
  end
  vim.list_extend(args, { "--", "env" })
  vim.list_extend(args, unset)
  vim.list_extend(args, set)
  return vim.list_extend(args, self.tool.cmd)
end

function M:start()
  local home = home_session()
  if not home then
    Util.error("Rex session of `$REX_BLOCK` not found")
    return
  end
  local res = json(self:cmd(home.session_id), { notify = true })
  local block = res and res.block_ids and res.block_ids[1]
  if not block then
    return
  end
  self.rex_session = home.session_id
  self.rex_block = block
  self.id = "rex " .. block
  self.mux_session = session_name(home)
  self.started = true
  local proc = (block_call(self.rex_session, block, "process") or {}).child
  self.rex_pid = proc and proc.pid
  local where = Config.cli.mux.create == "window" and "window" or "split"
  Util.info(("Started **%s** in a new Rex %s"):format(self.tool.name, where))
end

---@return table? block entry of `rex block ls`
function M:block()
  for _, b in ipairs((json({ "block", "ls", "-s", self.rex_session, "--json" }) or {}).blocks or {}) do
    if b.block_id == self.rex_block then
      return b
    end
  end
end

function M:is_running()
  if self.rex_pid then
    return vim.api.nvim_get_proc(self.rex_pid) ~= nil
  end
  return self.rex_block ~= nil and self:block() ~= nil
end

function M.sessions()
  local ret = {} ---@type sidekick.cli.session.State[]
  local tools = Config.tools()
  local sessions = (json({ "ls", "--json" }) or {}).sessions or {} ---@type sidekick.rex.Session[]
  local lists = json_all(vim.tbl_map(function(s)
    return { "block", "ls", "-s", s.session_id, "--json" }
  end, sessions))

  local blocks = {} ---@type { session: sidekick.rex.Session, id: string }[]
  for i, s in ipairs(sessions) do
    for _, b in ipairs(lists[i] and lists[i].blocks or {}) do
      if b.block_id ~= vim.env.REX_BLOCK and b.creator_name == "com.superlogical.terminal" then
        blocks[#blocks + 1] = { session = s, id = b.block_id }
      end
    end
  end
  local infos = json_all(vim.tbl_map(function(b)
    return { "block", "call", "-s", b.session.session_id, "-b", b.id, "process" }
  end, blocks))

  local procs = Procs.new()
  for i, b in ipairs(blocks) do
    local info = infos[i] or {}
    local child = info.child and procs:get(info.child.pid)
    if child then
      -- matches only processes on the block's own terminal
      procs:walk(child.pid, function(p)
        if p.tty ~= child.tty then
          return
        end
        for _, tool in pairs(tools) do
          if tool:is_proc(p) then
            ret[#ret + 1] = {
              id = "rex " .. b.id,
              cwd = p.cwd or (info.foreground or info.child).cwd,
              tool = tool,
              rex_session = b.session.session_id,
              rex_block = b.id,
              rex_pid = p.pid,
              mux_session = session_name(b.session),
              pids = Procs.pids(child.pid),
            }
            return true
          end
        end
      end)
    end
  end
  return ret
end

function M:send(text)
  local function send()
    rex({ "send", "-s", self.rex_session, "-b", self.rex_block }, { stdin = text })
  end
  if self.tool.mux_focus then
    rex({ "send", "-s", self.rex_session, "-b", self.rex_block, "\27[I" })
    vim.defer_fn(send, 50)
  else
    send()
  end
end

function M:submit()
  rex({ "send-key", "-s", self.rex_session, "-b", self.rex_block, "enter" })
end

---@param method string
---@param args? table
function M:api(method, args)
  local params = vim.tbl_extend("force", { session_id = self.rex_session, block_id = self.rex_block }, args or {})
  rex({ "api", "call", method, vim.json.encode(params) })
end

function M:is_home()
  local home = home_session()
  return home ~= nil and home.session_id == self.rex_session
end

---@param node? table layout node of `session.view`
---@param block string
---@return number[]? rect `{ x, y, width, height }` as fractions of the window
local function find_rect(node, block)
  if not node then
    return
  elseif node.block_id == block then
    return node.rect
  elseif node.split then
    return find_rect(node.split.before, block) or find_rect(node.split.after, block)
  end
end

---@param block string
---@return number? share of its window along the split axis, from the server's tiled layout
function M:share(block)
  local view = json({ "api", "call", "session.view", vim.json.encode({ session_id = self.rex_session }) })
  local axis = Config.cli.mux.split.vertical and 3 or 4
  for _, w in ipairs(view and view.windows or {}) do
    for _, layer in ipairs(w.layers or {}) do
      local rect = layer.kind == "tiled" and find_rect(layer.layout, block)
      if rect then
        return rect[axis]
      end
    end
  end
end

---@return number fraction of the anchor kept by nvim: the agent's share when hidden, else the configured split
function M:anchor_ratio()
  local agent = M._shares[self.rex_block]
  local anchor = self:share(vim.env.REX_BLOCK)
  if agent and anchor and agent < anchor then
    return math.min(math.max(1 - agent / anchor, 0.01), 0.99)
  end
  return 1 - split_pct() / 100
end

function M:place()
  local ratio = self:anchor_ratio()
  local direction = Config.cli.mux.split.vertical and "horizontal" or "vertical"
  self:api("session.move_block", { anchor_block_id = vim.env.REX_BLOCK, direction = direction, ratio = ratio })
  -- session.move_block does not apply `ratio` while a client displays the window
  rex({
    "api",
    "call",
    "session.resize_pane",
    vim.json.encode({
      session_id = self.rex_session,
      direction = direction,
      before_block_id = vim.env.REX_BLOCK,
      after_block_id = self.rex_block,
      ratio = ratio,
    }),
  })
end

function M:unplace()
  M._shares[self.rex_block] = self:share(self.rex_block)
  self:blur()
  self:api("session.detach_block")
end

function M:is_open()
  local block = self:block()
  return block ~= nil and block.placement == "placed"
end

function M:show()
  if self:is_home() and not self:is_open() then
    self:place()
  end
end

function M:hide()
  if self:is_home() and self:is_open() then
    self:unplace()
  end
end

function M:toggle()
  if not self:is_home() then
    return
  elseif self:is_open() then
    self:unplace()
  else
    self:place()
  end
end

function M:focus()
  rex({ "focus", "-s", self.rex_session, self.rex_block })
end

function M:blur()
  local home = home_session()
  if home then
    rex({ "focus", "-s", home.session_id, vim.env.REX_BLOCK })
  end
end

function M:is_focused()
  if not self:is_home() then
    return false
  end
  local view = json({ "api", "call", "session.view", vim.json.encode({ session_id = self.rex_session }) })
  if not view then
    return false
  end
  for _, w in ipairs(view.windows or {}) do
    if w.window_id == view.active_window_id then
      return w.focused_block_id == self.rex_block
    end
  end
  return false
end

return M
