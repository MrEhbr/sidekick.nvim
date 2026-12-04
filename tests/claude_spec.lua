---@module 'luassert'

local Config = require("sidekick.config")
local Location = require("sidekick.cli.context.location")

describe("claude format", function()
  local cases = {
    { name = "line", loc = { row = 5, col = 0 }, kind = "line", want = "@a.lua#L5" },
    {
      name = "line range",
      loc = { range = { from = { 5, 0 }, to = { 7, 0 }, kind = "line" } },
      kind = "line",
      want = "@a.lua#L5-7",
    },
    { name = "position", loc = { row = 5, col = 2 }, kind = "position", want = "@a.lua#L5 :C3" },
  }
  for _, case in ipairs(cases) do
    it(case.name, function()
      local loc = vim.tbl_extend("force", { name = "/p/a.lua", cwd = "/p" }, case.loc)
      local text = Location.get(loc, { kind = case.kind })
      assert.are.same(case.want, Config.get_tool("claude"):format(text))
    end)
  end
end)
