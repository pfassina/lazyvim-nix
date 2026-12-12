-- End-to-end check run inside the Nix build sandbox by test/e2e/home-manager/default.nix.
--
-- default.nix schedules this from VimEnter, so it runs after startup and
-- after the VimEnter handlers of LazyVim, plugins and the user's config.
-- The script completes startup the way a UI would, loads every plugin,
-- exercises the treesitter parsers and queries, runs the profile's own
-- assertions (profiles/<name>.lua, when present) and health checks, and
-- exits non-zero if anything went wrong. The sandbox has no network, so
-- any plugin lazy.nvim would have to clone shows up as a failure here.

local failures = {}
local seen_failures = {}

-- Identical failures are reported once (e.g. an error notification passing
-- through more than one notify wrapper)
local function fail(msg)
  if not seen_failures[msg] then
    seen_failures[msg] = true
    failures[#failures + 1] = msg
  end
end

local function eq(what, got, want)
  if got ~= want then
    fail(("%s: expected %s, got %s"):format(what, vim.inspect(want), vim.inspect(got)))
  end
end

local function log(fmt, ...)
  io.stdout:write("e2e: " .. fmt:format(...) .. "\n")
end

local function settle(ms)
  vim.wait(ms or 200, function()
    return false
  end)
end

local function finish()
  if #failures == 0 then
    log("all checks passed")
    vim.cmd("qall!")
  else
    log("%d failure(s)", #failures)
    for _, msg in ipairs(failures) do
      io.stdout:write("  - " .. msg:gsub("\n", "\n    ") .. "\n")
    end
    vim.cmd("cquit 1")
  end
end

-- Error notifications fail the run. Plugins such as noice.nvim and the
-- snacks notifier replace vim.notify when they load, so the hook is
-- re-installed (wrapping whatever is current) after every step that can
-- load plugins.
local notify_hook
local function hook_notify()
  if vim.notify == notify_hook then
    return
  end
  local inner = vim.notify
  notify_hook = function(msg, level, opts)
    if level and level >= vim.log.levels.ERROR then
      fail("notify: " .. tostring(msg))
    end
    return inner(msg, level, opts)
  end
  vim.notify = notify_hook
  -- noice.nvim reports an error when vim.notify is not its own handler;
  -- point its handler at the wrapper, which still calls noice
  local noice_notify = package.loaded["noice.source.notify"]
  if noice_notify and noice_notify.notify == inner then
    noice_notify.notify = notify_hook
  end
end

-- Lines that are errors: E-numbered errors, anything starting with "Error",
-- and Lua tracebacks
local error_patterns = {
  "^E%d+:",
  "^Error",
  "stack traceback",
}
local function is_error_line(line)
  for _, pat in ipairs(error_patterns) do
    if line:find(pat) then
      return true
    end
  end
  return false
end

local ok, err = xpcall(function()
  hook_notify()

  -- Headless Neovim never attaches a UI, so UIEnter never fires and lazy.nvim
  -- would never trigger VeryLazy, where LazyVim loads its keymaps, the
  -- user's keymaps.lua/autocmds.lua and many plugins. Fire it as a UI would.
  vim.api.nvim_exec_autocmds("UIEnter", { modeline = false })
  if not vim.wait(5000, function()
    return vim.g.did_very_lazy == true
  end) then
    fail("VeryLazy did not fire after UIEnter")
  end
  settle(500)
  hook_notify()

  -- LazyVim itself
  if not _G.LazyVim then
    fail("LazyVim global is not defined: LazyVim did not load")
  end

  -- Every plugin must come from the Nix store: anything else means lazy.nvim
  -- tried (and, without network, failed) to install it.
  local Config = require("lazy.core.config")
  local names = vim.tbl_keys(Config.plugins)
  table.sort(names)
  for _, name in ipairs(names) do
    local plugin = Config.plugins[name]
    if not plugin._.installed then
      fail(("plugin %s is not installed (dir: %s)"):format(name, plugin.dir))
    elseif not vim.startswith(plugin.dir, "/nix/store/") then
      fail(("plugin %s is not provided by Nix (dir: %s)"):format(name, plugin.dir))
    end
  end
  log("%d plugins in spec", #names)
  if #names == 0 then
    fail("no plugins in the lazy.nvim spec")
  end

  -- Load every plugin, including lazy-loaded ones, so their config functions
  -- run. One at a time, in a stable order, the way a user triggering each
  -- plugin would.
  for _, name in ipairs(names) do
    require("lazy").load({ plugins = { name } })
    hook_notify()
  end
  settle(500)
  hook_notify()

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
  log("%d treesitter parsers checked", #parsers)
  if #parsers == 0 then
    fail("no treesitter parsers installed in " .. parser_dir)
  end

  -- Open a Lua buffer so FileType/LazyFile handlers and highlighting run.
  local sample = vim.fn.tempname() .. ".lua"
  vim.fn.writefile({ "local x = { 1, 2, 3 }", "return x" }, sample)
  vim.cmd.edit(sample)
  settle(500)
  hook_notify()
  eq("filetype of a .lua file", vim.bo.filetype, "lua")
  if not vim.treesitter.highlighter.active[vim.api.nvim_get_current_buf()] then
    fail("treesitter highlighting is not active in a lua buffer")
  end

  -- Profile-specific assertions: what this profile's configuration should
  -- have changed. The current buffer is the Lua sample.
  local profile_check = os.getenv("E2E_PROFILE_CHECK") or ""
  if profile_check ~= "" then
    dofile(profile_check)({ fail = fail, eq = eq })
  end

  -- Health checks: any ERROR is a failure, except the ones that are expected
  -- under Nix: parsers are pre-built, so no compiler or tree-sitter CLI is
  -- needed, and luarocks is not used.
  local expected_health_errors = {
    "/hererocks/bin/luarocks} not installed",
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
    if is_error_line(line) then
      fail("message: " .. line)
    end
  end
end, debug.traceback)

if not ok then
  fail("check script crashed: " .. tostring(err))
end

finish()
