# Exercise repository identities with real lazy.nvim spec merging and dev paths.
{ pkgs, testLib, ... }:

let
  inherit (pkgs) lib;
  devPathLib = import ../../nix/lib/dev-path.nix {
    inherit lib pkgs;
    pluginMappings = {
      "nvim-mini/mini.ai" = { package = "mini-nvim"; module = "mini.ai"; };
      "nvim-mini/mini.pairs" = { package = "mini-nvim"; module = "mini.pairs"; };
    };
  };
  inherit (devPathLib) createDevPath getLinkName getLinkPath generateDevPluginSpecs;
  fakePlugin = name: pkgs.runCommand "fake-${name}" {} ''
    mkdir -p $out
    echo "${name}" > $out/marker
  '';
  fakeCatppuccin = fakePlugin "catppuccin";
  fakeOther = fakePlugin "other-nvim";
  fakeMini = fakePlugin "mini-nvim";
  fakeTrouble = pkgs.runCommand "fake-trouble" {} ''
    mkdir -p $out/lua/trouble
    echo "return {}" > $out/lua/trouble/init.lua
  '';
  specs = [
    { name = "catppuccin/nvim"; }
    { name = "other/nvim"; }
    { name = "nvim-mini/mini.ai"; }
    { name = "nvim-mini/mini.pairs"; }
    { name = "nvim-mini/mini.ai"; }
    { name = "owner/unresolved-plugin"; }
    { name = "folke/trouble.nvim"; }
  ];
  resolved = [ fakeCatppuccin fakeOther fakeMini fakeMini fakeMini null fakeTrouble ];
  devPath = createDevPath specs resolved;
  devSpecs = generateDevPluginSpecs devPathLib specs resolved;
  starterPatcher = import ../../nix/lib/starter-patcher.nix { inherit lib; };
  # Return the generated options so the test can normalize its own plugin specs.
  config = pkgs.writeText "dev-path-config.lua" (builtins.replaceStrings
    [ ''require("lazy").setup({'' "\n})" ] [ "return {" "\n}" ]
    (starterPatcher.patchStarterConfig {
    inherit devPath;
    lazyNvimPath = "${pkgs.vimPlugins.lazy-nvim}";
    availableDevSpecs = devSpecs;
    extrasImportSpecs = [];
    starterLua = builtins.readFile ../../data/starter-lazy.lua;
  }));
  behavior = pkgs.writeText "dev-path-behavior.lua" ''
    vim.opt.rtp:prepend("${pkgs.vimPlugins.lazy-nvim}")
    local config = dofile("${config}")
    local Config = require("lazy.core.config")
    Config.options = vim.tbl_deep_extend("force", Config.defaults, {
      root = vim.fn.stdpath("data") .. "/lazy",
      dev = config.dev,
    })
    local specs = {
      -- LazyVim's colorscheme spec uses a name unlike the repository basename.
      { "catppuccin/nvim", name = "catppuccin", opts = { flavour = "mocha" } },
      { "other/nvim", name = "other" },
      { "nvim-mini/mini.ai" },
      { "nvim-mini/mini.pairs" },
      { "folke/trouble.nvim" },
      ${lib.concatStringsSep "\n      " devSpecs}
    }
    local Spec = require("lazy.core.plugin").Spec
    -- Dev specs only point at Nix packages; on their own they enable nothing.
    local dev_only = Spec.new({
      ${lib.concatStringsSep "\n      " devSpecs}
    }, { pkg = false })
    assert(vim.tbl_isempty(dev_only.plugins), "dev specs alone must not enable plugins")
    local spec = Spec.new(specs, { pkg = false })
    assert(#spec.notifs == 0, vim.inspect(spec.notifs))
    local plugins = spec.plugins
    assert(plugins.nvim == nil, "phantom basename-only nvim plugin")
    assert(plugins.catppuccin.dev and plugins.catppuccin.pin)
    assert(plugins.catppuccin.opts.flavour == "mocha", "renamed spec did not merge")
    assert(plugins.catppuccin.dir == "${devPath}/catppuccin--nvim/nvim")
    assert(vim.uv.fs_realpath(plugins.catppuccin.dir) == "${fakeCatppuccin}")
    -- A second repository with the same basename must retain its own package.
    assert(vim.uv.fs_realpath(config.dev.path({ url = "https://github.com/other/nvim.git", name = "renamed" })) == "${fakeOther}")
    assert(config.dev.path({ "catppuccin/nvim", name = "renamed" }) == plugins.catppuccin.dir)
    assert(config.dev.path({ name = "local-plugin" }) == "${devPath}/local-plugin", "no-URL plugin must fall back to its name")
    for _, module in ipairs({ "mini.ai", "mini.pairs" }) do
      assert(vim.uv.fs_realpath(plugins[module].dir) == "${fakeMini}")
      assert(vim.uv.fs_realpath("${devPath}/" .. module) == "${fakeMini}")
    end
    -- lazy.nvim finds a plugin by its directory basename to load it on require().
    Config.spec = spec
    local trouble = plugins["trouble.nvim"]
    assert(trouble.dir == "${devPath}/folke--trouble.nvim/trouble.nvim")
    assert(require("lazy.core.plugin").find(trouble.dir .. "/lua/trouble/init.lua") == trouble,
      "lazy.nvim cannot map the dev path back to its plugin")
    print("Renamed catppuccin merges by URL; repository dev paths and mini modules resolve Nix packages")
  '';
in {
  test-dev-link-name = testLib.testEval "dev-link-name"
    (getLinkName "catppuccin/nvim") "catppuccin--nvim";

  test-dev-path-creates-symlinks = testLib.runTest "dev-path-creates-symlinks"
    ''[ -L "${devPath}/catppuccin--nvim/nvim" ] && [ -L "${devPath}/other--nvim/nvim" ] && [ -L "${devPath}/folke--trouble.nvim/trouble.nvim" ] && [ -L "${devPath}/mini.ai" ] && [ -L "${devPath}/mini.pairs" ]'';

  test-dev-path-links-point-to-plugins = testLib.runTest "dev-path-links-point-to-plugins"
    ''[ "$(readlink "${devPath}/catppuccin--nvim/nvim")" = "${fakeCatppuccin}" ] && [ "$(readlink "${devPath}/other--nvim/nvim")" = "${fakeOther}" ]'';

  # Five repository directories plus two preserved module aliases; duplicates
  # and unresolved plugins must not add links.
  test-dev-path-dedup-and-null-filtering = testLib.runTest "dev-path-dedup-and-null-filtering"
    ''[ "$(ls "${devPath}" | wc -l)" -eq 7 ]'';

  test-dev-link-path = testLib.testEval "dev-link-path"
    (getLinkPath "folke/trouble.nvim") "folke--trouble.nvim/trouble.nvim";

  test-dev-specs-format = testLib.testEval "dev-specs-format"
    (builtins.head devSpecs) ''{ "catppuccin/nvim", dev = true, pin = true, optional = true },'';

  test-dev-specs-exclusions = testLib.testEval "dev-specs-exclusions"
    (builtins.length (generateDevPluginSpecs devPathLib [
      { name = "nvim-treesitter/nvim-treesitter"; }
      { name = "nvim-treesitter/nvim-treesitter-textobjects"; }
      { name = "owner/unresolved-plugin"; }
    ] [ fakeMini fakeMini null ])) 1;

  test-dev-path-lazy-identity = pkgs.runCommand "test-dev-path-lazy-identity" {
    nativeBuildInputs = [ pkgs.neovim-unwrapped ];
  } ''
    export HOME=$TMPDIR/home
    export XDG_CONFIG_HOME=$HOME/config XDG_DATA_HOME=$HOME/data
    export XDG_STATE_HOME=$HOME/state XDG_CACHE_HOME=$HOME/cache
    mkdir -p "$XDG_DATA_HOME/nvim/lazy"
    ln -s ${pkgs.vimPlugins.lazy-nvim} "$XDG_DATA_HOME/nvim/lazy/lazy.nvim"
    nvim --headless -u NONE -l ${behavior}
    touch $out
  '';
}
