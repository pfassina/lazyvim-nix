-- End-to-end check run inside the Nix build sandbox by test/e2e/home-manager/default.nix.
--
-- Neovim has already started with the generated config by the time this runs.
-- The script loads every plugin, exercises the treesitter parsers and
-- queries, runs health checks, and exits non-zero if anything went wrong.
-- The sandbox has no network, so any plugin lazy.nvim would have to clone
-- shows up as a failure here.

local failures = {}

local function fail(msg)
  failures[#failures + 1] = msg
end

local function finish()
  local out = io.stdout
  if #failures == 0 then
    out:write("e2e: all checks passed\n")
    vim.cmd("qall!")
  else
    out:write(("e2e: %d failure(s)\n"):format(#failures))
    for _, msg in ipairs(failures) do
      out:write("  - " .. msg:gsub("\n", "\n    ") .. "\n")
    end
    vim.cmd("cquit 1")
  end
end

local ok, err = xpcall(function()
  -- Collect error notifications from here on. Errors raised before this point
  -- are caught via :messages and the stderr scan in default.nix.
  local orig_notify = vim.notify
  vim.notify = function(msg, level, opts)
    if level and level >= vim.log.levels.ERROR then
      fail("notify: " .. tostring(msg))
    end
    return orig_notify(msg, level, opts)
  end

  -- Let VeryLazy and anything scheduled during startup run.
  vim.wait(1000, function()
    return false
  end)

  -- LazyVim itself
  if not _G.LazyVim then
    fail("LazyVim global is not defined: LazyVim did not load")
  end

  -- Every plugin must come from the Nix store: anything else means lazy.nvim
  -- tried (and, without network, failed) to install it.
  local Config = require("lazy.core.config")
  local count = 0
  for name, plugin in pairs(Config.plugins) do
    count = count + 1
    if not plugin._.installed then
      fail(("plugin %s is not installed (dir: %s)"):format(name, plugin.dir))
    elseif not vim.startswith(plugin.dir, "/nix/store/") then
      fail(("plugin %s is not provided by Nix (dir: %s)"):format(name, plugin.dir))
    end
  end
  io.stdout:write(("e2e: %d plugins in spec\n"):format(count))

  -- Load every plugin, including lazy-loaded ones, so their config functions
  -- run. One at a time, in a stable order, the way a user triggering each
  -- plugin would.
  local names = vim.tbl_keys(Config.plugins)
  table.sort(names)
  for _, name in ipairs(names) do
    require("lazy").load({ plugins = { name } })
  end
  vim.wait(1000, function()
    return false
  end)

  -- Treesitter: every installed parser must load, and its queries must parse
  -- against it (catches ABI and parser/query version mismatches).
  local parser_dir = vim.fn.stdpath("data") .. "/site/parser"
  local parsers = vim.fn.glob(parser_dir .. "/*.so", false, true)
  for _, so in ipairs(parsers) do
    local lang = vim.fn.fnamemodify(so, ":t:r")
    local loaded, lerr = pcall(vim.treesitter.language.add, lang)
    if not loaded then
      fail(("treesitter parser %s failed to load: %s"):format(lang, lerr))
    else
      for _, kind in ipairs({ "highlights", "injections", "folds", "indents", "locals" }) do
        local qok, qerr = pcall(vim.treesitter.query.get, lang, kind)
        if not qok then
          fail(("treesitter query %s/%s is invalid: %s"):format(lang, kind, qerr))
        end
      end
    end
  end
  io.stdout:write(("e2e: %d treesitter parsers checked\n"):format(#parsers))

  -- Open a Lua buffer so FileType/LazyFile handlers and highlighting run.
  local sample = vim.fn.tempname() .. ".lua"
  vim.fn.writefile({ "local x = { 1, 2, 3 }", "return x" }, sample)
  vim.cmd.edit(sample)
  vim.wait(500, function()
    return false
  end)
  if vim.bo.filetype ~= "lua" then
    fail("opening a .lua file did not set filetype=lua")
  end
  if #parsers > 0 and not vim.treesitter.highlighter.active[vim.api.nvim_get_current_buf()] then
    fail("treesitter highlighting is not active in a lua buffer")
  end

  -- Health checks: any ERROR is a failure, except the ones that are expected
  -- under Nix: parsers are pre-built, so no compiler or tree-sitter CLI is
  -- needed, and luarocks is not used.
  local expected_health_errors = {
    "luarocks",
    "`C compiler` is not installed",
    "`tree-sitter (CLI)` is not installed",
  }
  local function expected(line)
    for _, pat in ipairs(expected_health_errors) do
      if line:find(pat, 1, true) then
        return true
      end
    end
    return false
  end
  for _, mod in ipairs({ "lazy", "lazyvim" }) do
    vim.cmd("checkhealth " .. mod)
    local lines = vim.api.nvim_buf_get_lines(0, 0, -1, false)
    for _, line in ipairs(lines) do
      if line:match("ERROR") and not expected(line) then
        fail(("checkhealth %s: %s"):format(mod, vim.trim(line)))
      end
    end
    vim.cmd("bwipeout!")
  end

  -- Error messages that reached :messages during startup or loading.
  local messages = vim.api.nvim_exec2("messages", { output = true }).output
  for line in vim.gsplit(messages, "\n", { plain = true }) do
    if line:match("^E%d+:") or line:match("^Error") or line:match("stack traceback") then
      fail("message: " .. line)
    end
  end
end, debug.traceback)

if not ok then
  fail("check script crashed: " .. tostring(err))
end

finish()
