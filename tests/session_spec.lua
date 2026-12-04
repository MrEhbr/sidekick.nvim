---@module 'luassert'

local Config = require("sidekick.config")
local Session = require("sidekick.cli.session")
local Watch = require("sidekick.cli.watch")

describe("session watch", function()
  local orig = {}
  local watching = false

  local Fake = { external = true }
  Fake.__index = Fake
  function Fake:start() end
  function Fake:is_running()
    return true
  end

  before_each(function()
    orig.enable, orig.disable, orig.watch = Watch.enable, Watch.disable, Config.cli.watch
    watching = false
    Watch.enable = function()
      watching = true
    end
    Watch.disable = function()
      watching = false
    end
    Session.register("fake", Fake)
  end)

  after_each(function()
    Watch.enable, Watch.disable, Config.cli.watch = orig.enable, orig.disable, orig.watch
    Session.backends.fake = nil
    Session._attached = {}
  end)

  ---@param cwd string
  local function attach(cwd)
    return Session.attach(Session.new({ tool = "claude", backend = "fake", cwd = cwd }))
  end

  it("watches while an external session is attached", function()
    local a, b = attach("/a"), attach("/b")
    assert.is_true(watching)
    Session.detach(a)
    assert.is_true(watching)
    Session.detach(b)
    assert.is_false(watching)
  end)

  it("does not watch when disabled", function()
    Config.cli.watch = false
    attach("/a")
    assert.is_false(watching)
  end)
end)
