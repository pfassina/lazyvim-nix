# lazyvim-nix

A bleeding edge Nix flake for [LazyVim](https://www.lazyvim.org/) that automatically tracks LazyVim releases and provides zero-configuration setup for NixOS and home-manager users.

**🚀 Always up-to-date**: Automatically tracks LazyVim releases and uses the latest plugin versions at the time of each LazyVim release.

[![Documentation](https://img.shields.io/badge/docs-wiki-blue)](https://github.com/pfassina/lazyvim-nix/wiki)

## Quick Start

Add to your flake inputs:

```nix
{
  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
    home-manager.url = "github:nix-community/home-manager";
    lazyvim.url = "github:pfassina/lazyvim-nix";
  };

  outputs = { nixpkgs, home-manager, lazyvim, ... }: {
    # Your system configuration
  };
}
```

Enable in your home-manager configuration:

```nix
{
  imports = [ lazyvim.homeManagerModules.default ];
  programs.lazyvim.enable = true;
}
```

That's it! Open `nvim` and enjoy LazyVim.

### Version Pinning

Pin to a specific LazyVim release:
```nix
lazyvim.url = "github:pfassina/lazyvim-nix/v15.13.0";  # Pin to v15.13.0
```

## Basic Configuration

### Language Support

```nix
programs.lazyvim = {
  enable = true;

  extras = {
    lang.nix.enable = true;
    lang.python = {
      enable = true;
      installDependencies = true;        # Install ruff
      installRuntimeDependencies = true; # Install python3
    };
    lang.go = {
      enable = true;
      installDependencies = true;        # Install gopls, gofumpt, etc.
      installRuntimeDependencies = true; # Install go compiler
    };
  };

  # Additional packages (optional)
  extraPackages = with pkgs; [
    nixd       # Nix LSP
    alejandra  # Nix formatter
  ];

  # Only needed for languages not covered by LazyVim extras
  treesitterParsers = with pkgs.vimPlugins.nvim-treesitter-parsers; [
    wgsl      # WebGPU Shading Language
    templ     # Go templ files
  ];
};
```

**Note:** Treesitter grammars are [installed automatically](https://github.com/pfassina/lazyvim-nix/wiki/Configuration-Reference#treesitterparsers) based on enabled language extras.

### Dependency Control

Control which packages get installed automatically:

```nix
programs.lazyvim = {
  enable = true;

  # Core LazyVim dependencies (git, ripgrep, fd, etc.)
  installCoreDependencies = true;  # default: true

  extras = {
    lang.typescript = {
      enable = true;
      installDependencies = false;        # Skip typescript tools
      installRuntimeDependencies = true;  # But install nodejs
    };
  };
};
```

**Note:** Dependencies are opt-in per language. Set to `false` to manage packages manually via `extraPackages`.

**⚠️ Experimental:** Automatic dependency installation is experimental and might not cover all required packages. Use `extraPackages` for missing dependencies.

### Custom Configuration

#### Option 1: Inline Configuration

```nix
programs.lazyvim = {
  enable = true;

  config = {
    options = ''
      vim.opt.relativenumber = false
      vim.opt.wrap = true
    '';

    keymaps = ''
      vim.keymap.set("n", "<leader>w", "<cmd>w<cr>", { desc = "Save" })
    '';
  };

  plugins = {
    colorscheme = ''
      return {
        "catppuccin/nvim",
        opts = { flavour = "mocha" },
      }
    '';
  };
};
```

Nix-managed plugin overrides should use the full `owner/repo` identifier, as above.
They merge with LazyVim's specs by repository URL, including plugins with a custom
`name` such as `catppuccin`. Dev paths use `owner--repo` links rather than the
overridable plugin name, so repositories sharing a basename keep separate Nix
packages. Multi-module packages retain their module links.

Plugin specs can also be written as Nix attrsets instead of Lua strings, using the `lazyConfig` helper from the flake's `lib` output:

```nix
programs.lazyvim.plugins = {
  colorscheme = inputs.lazyvim-nix.lib.lazyConfig {
    plugin = "catppuccin/nvim";
    opts = { flavour = "mocha"; };
  };

  # A list generates multiple specs in one file; embed Lua code
  # (e.g. functions) with lib.generators.mkLuaInline from nixpkgs
  editor = inputs.lazyvim-nix.lib.lazyConfig [
    { plugin = "neovim/nvim-lspconfig"; opts.servers.nixd = { }; }
    { plugin = "folke/noice.nvim";
      opts.routes = lib.generators.mkLuaInline "function() return my_routes end"; }
  ];
};
```

This works anywhere a Lua string is expected, including extras `config` overrides.

#### Option 2: File-based Configuration

For larger configurations, you can organize your LazyVim config files in a directory:

```nix
programs.lazyvim = {
  enable = true;
  configFiles = ./my-lazyvim-config;
};
```

Directory structure:
```
my-lazyvim-config/
├── config/
│   ├── keymaps.lua
│   ├── options.lua
│   └── autocmds.lua
├── plugins/
│   ├── colorscheme.lua
│   ├── lsp-config.lua
│   └── editor.lua
├── after/
│   └── queries/
│       └── elixir/
│           └── injections.scm
├── ftplugin/
│   └── nix.lua
└── snippets/
    └── global.json
```

Besides `config/` and `plugins/` (also accepted under a `lua/` prefix), the following runtime directories are copied to the Neovim config root as-is: `after/`, `colors/`, `ftplugin/`, `indent/`, `lsp/`, `queries/`, `snippets/`, `spell/`, and `syntax/`. This lets you ship treesitter query extensions, filetype plugins, snippets, and similar runtime files alongside your Lua config.

`pack/` and `parser/` are intentionally **not** copied: plugins are managed through the Nix plugin system, and treesitter parsers through the `treesitterParsers` option.

**Note:** You can mix `configFiles` with inline `config` and `plugins` options, but you cannot configure the same file in both places. For example, if `configFiles` contains `config/keymaps.lua`, you cannot also set `config.keymaps`.

#### Pinning your own plugins with `lazy-lock.json`

Plugins you add in `plugins/*.lua` that are not provided by LazyVim core or your enabled extras are installed like this:

- **Found in nixpkgs:** they come from the Nix store, pinned by your `nixpkgs` input, instead of being cloned by lazy.nvim. `:Lazy update` no longer updates them; they change with `nix flake update`.
- **Not in nixpkgs and not locked:** lazy.nvim clones and updates them as before.

To pin and update them independently of `nixpkgs`, put lazy.nvim's `lazy-lock.json` at the root of `configFiles`:

```json
{
  "vim-fugitive": { "branch": "master", "commit": "3b753cf8c6a4dcde6edee8827d464ba9b8c4a6f0" }
}
```

With `pluginSource = "latest"` (the default), locked plugins are built from the recorded commit. With `pluginSource = "nixpkgs"`, the nixpkgs package is used and the lock is only a fallback for plugins nixpkgs lacks. Plugins without a lock entry keep resolving from nixpkgs. Plugins that LazyVim itself manages keep LazyVim's pin.

Since `:Lazy update` cannot write under Nix, update the lock with the bundled app, the equivalent of `:Lazy update` for your plugins:

```bash
nix run github:pfassina/lazyvim-nix#update-user-plugins -- ./my-lazyvim-config            # all
nix run github:pfassina/lazyvim-nix#update-user-plugins -- ./my-lazyvim-config vim-fugitive # selected
```

It follows each plugin's locked branch (or the remote default branch for new entries) and keeps the lazy.nvim file format, so an existing `lazy-lock.json` can be reused as is.

## Key Features

- 🚀 **Always up-to-date** - Automatically tracks LazyVim releases with latest plugin versions
- ✅ **Zero-configuration setup** - Just enable and go
- 🤖 **Reproducible builds** - Core and Extra LazyVim plugins locked and in dev mode.

## Documentation

📖 **[Getting Started](https://github.com/pfassina/lazyvim-nix/wiki/Getting-Started)** - Complete setup guide

⚙️ **[Configuration Reference](https://github.com/pfassina/lazyvim-nix/wiki/Configuration-Reference)** - Module options and configuration

🎯 **[LazyVim Extras](https://github.com/pfassina/lazyvim-nix/wiki/LazyVim-Extras)** - Language and feature support

🔧 **[Plugin Sourcing Strategy](https://github.com/pfassina/lazyvim-nix/wiki/Plugin-Sourcing-Strategy)** - How plugins are resolved and managed

🚨 **[Troubleshooting](https://github.com/pfassina/lazyvim-nix/wiki/Troubleshooting)** - Common issues and solutions

## Updating

```bash
nix flake update          # Update to latest LazyVim
home-manager switch       # Apply changes
```

Your own plugins found in nixpkgs update with `nix flake update` too, not with `:Lazy update`. Those pinned in `lazy-lock.json` are updated separately, see [Pinning your own plugins](#pinning-your-own-plugins-with-lazy-lockjson).

## Acknowledgments

- [LazyVim](https://github.com/LazyVim/LazyVim) by [@folke](https://github.com/folke)
- Inspired by [@azuwis](https://github.com/azuwis)'s Nix setup

## License

MIT
