-- Assertions for the extras profile (see check.lua)
return function(t)
  -- Explicitly enabled extras win over LazyVim's defaults
  for group, want in pairs({ picker = "fzf", cmp = "blink.cmp", explorer = "snacks", ts_lsp = "vtsls" }) do
    local d = LazyVim.config.get_default(group)
    t.eq("default " .. group, d and d.name, want)
  end

  -- installDependencies puts the extra's LSP server, formatter and linter on PATH
  for _, tool in ipairs({ "nil", "nixfmt", "statix" }) do
    t.eq(tool .. " executable (lang.nix installDependencies)", vim.fn.executable(tool), 1)
  end

  -- programs.lazyvim.config.options
  t.eq("relativenumber (config.options)", vim.o.relativenumber, false)

  -- extras.coding.yanky.config override merged into the plugin's opts
  local Plugin = require("lazy.core.plugin")
  local yanky = require("lazy.core.config").plugins["yanky.nvim"]
  local opts = yanky and Plugin.values(yanky, "opts", false) or {}
  t.eq("yanky highlight.timer (extra config override)", vim.tbl_get(opts, "highlight", "timer"), 300)
end
