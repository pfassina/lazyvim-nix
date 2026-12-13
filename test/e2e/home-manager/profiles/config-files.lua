-- Assertions for the config-files profile (see check.lua): each file in
-- config-files/ must have taken effect. The current buffer is a Lua file.
return function(t)
  -- config/options.lua
  t.eq("relativenumber (config/options.lua)", vim.o.relativenumber, false)
  t.eq("wrap (config/options.lua)", vim.o.wrap, true)

  -- config/keymaps.lua (loaded on VeryLazy)
  t.eq("<leader>W mapping (config/keymaps.lua)", vim.fn.maparg("<leader>W", "n"), "<Cmd>w<CR>")

  -- config/autocmds.lua (loaded on VeryLazy)
  t.eq("FileType autocmd (config/autocmds.lua)", vim.b.e2e_user_autocmd, true)

  -- after/ftplugin/lua.lua
  t.eq("shiftwidth (after/ftplugin/lua.lua)", vim.bo.shiftwidth, 3)

  -- plugins/colorscheme.lua merged into tokyonight's opts
  local Plugin = require("lazy.core.plugin")
  local tokyonight = require("lazy.core.config").plugins["tokyonight.nvim"]
  local opts = tokyonight and Plugin.values(tokyonight, "opts", false) or {}
  t.eq("tokyonight style (plugins/colorscheme.lua)", opts.style, "night")

  -- plugins/user.lua: user plugins outside LazyVim, served from the dev path
  -- (check.lua already requires every plugin to come from the Nix store)
  local plugins = require("lazy.core.config").plugins
  for _, name in ipairs({ "vim-fugitive", "gutterglow.nvim" }) do
    local plugin = plugins[name]
    t.eq(name .. " is a dev plugin (plugins/user.lua)", plugin and plugin.dev, true)
  end

  -- vim-fugitive: packaged in nixpkgs, not in lazy-lock.json
  t.eq(":Git command (vim-fugitive)", vim.fn.exists(":Git"), 2)

  -- gutterglow.nvim: not in nixpkgs, built from the commit in lazy-lock.json
  t.eq("gutterglow loads (lazy-lock.json)", (pcall(require, "gutterglow")), true)
end
