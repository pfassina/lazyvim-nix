-- Plugins that are not part of LazyVim: one packaged in nixpkgs and one only
-- available from its repository, pinned by ../lazy-lock.json.
return {
  { "tpope/vim-fugitive", cmd = { "Git", "G" } },
  { "mrolli/gutterglow.nvim", event = "VeryLazy", opts = {} },
}
