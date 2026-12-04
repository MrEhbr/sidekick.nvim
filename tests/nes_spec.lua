---@module 'luassert'

local Config = require("sidekick.config")
local Nes = require("sidekick.nes")

describe("nes enabled option", function()
  local buf
  local original_enabled

  before_each(function()
    original_enabled = Config.nes.enabled
    buf = vim.api.nvim_create_buf(false, true)
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "local foo" })
    vim.api.nvim_set_current_buf(buf)
    vim.g.sidekick_nes = nil
    vim.b[buf].sidekick_nes = nil
  end)

  after_each(function()
    if vim.api.nvim_buf_is_valid(buf) then
      vim.api.nvim_buf_delete(buf, { force = true })
    end
    vim.g.sidekick_nes = nil
    vim.b.sidekick_nes = nil
    Config.nes.enabled = original_enabled
    Nes._edits = {}
  end)

  it("is enabled by default", function()
    assert.is_true(Config.nes.enabled(buf))
  end)

  it("honors global toggle", function()
    vim.g.sidekick_nes = false
    assert.is_false(Config.nes.enabled(buf))
  end)

  it("honors buffer toggle", function()
    vim.b[buf].sidekick_nes = false
    assert.is_false(Config.nes.enabled(buf))
  end)

  it("filters pending edits when disabled", function()
    local version = vim.lsp.util.buf_versions[buf] or 0
    vim.lsp.util.buf_versions[buf] = version
    ---@type sidekick.NesEdit
    Nes._edits = {
      {
        buf = buf,
        from = { 0, 0 },
        to = { 0, 0 },
        text = "",
        range = {
          start = { line = 0, character = 0 },
          ["end"] = { line = 0, character = 0 },
        },
        textDocument = { uri = "", version = version },
        command = { title = "", command = "" },
      },
    }

    vim.g.sidekick_nes = false
    assert.are.same({}, Nes.get(buf))
  end)
end)

describe("nes update", function()
  local orig_get_client
  local bufs = {} ---@type integer[]

  before_each(function()
    orig_get_client = Config.get_client
    bufs = { vim.api.nvim_create_buf(false, true), vim.api.nvim_create_buf(false, true) }
    vim.api.nvim_set_current_buf(bufs[1])
  end)

  after_each(function()
    Config.get_client = orig_get_client
    for _, b in ipairs(bufs) do
      vim.api.nvim_buf_delete(b, { force = true })
    end
  end)

  local cases = {
    { name = "requests edits for the current buffer", buf = 1, want = 1 },
    { name = "skips a buffer that is no longer current", buf = 2, want = 0 },
  }
  for _, case in ipairs(cases) do
    it(case.name, function()
      local requests = 0
      Config.get_client = function()
        return {
          id = 1,
          offset_encoding = "utf-16",
          request = function()
            requests = requests + 1
            return true, nil
          end,
        }
      end
      Nes.update({ buf = bufs[case.buf] })
      assert.are.same(case.want, requests)
    end)
  end
end)
