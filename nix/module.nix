# LazyVim Nix module - Main entry point
{ config, lib, pkgs, ... }:

with lib;

let
  cfg = config.programs.lazyvim;

  # Import all library modules
  dataLib = import ./lib/data-loading.nix { inherit lib pkgs; };
  pluginLib = import ./lib/plugin-resolution.nix {
    inherit lib pkgs;
    inherit (dataLib) pluginMappings;
    inherit (cfg) ignoreBuildNotifications;
  };
  devPathLib = import ./lib/dev-path.nix {
    inherit lib pkgs;
    inherit (dataLib) pluginMappings;
  };
  treesitterLib = import ./lib/treesitter.nix {
    inherit lib pkgs;
    inherit (dataLib) treesitterMappings;
    inherit (dataLib) extractLang;
    inherit (cfg) ignoreBuildNotifications;
  };
  dependenciesLib = import ./lib/dependencies.nix {
    inherit lib pkgs;
    inherit (dataLib) dependencies;
    inherit (cfg) ignoreBuildNotifications;
  };
  configLib = import ./lib/config-generation.nix { inherit lib; };
  fileLib = import ./lib/file-scanning.nix { inherit lib; };

  # Helper function to collect enabled extras
  getEnabledExtras = extrasConfig:
    let
      flattenExtras = categoryName: prefix: node:
        let
          isExtraEnabled = node.enable or false;
          current = if isExtraEnabled then [{
            name = prefix;
            config = node.config or "";
          }] else
             [];
          metaChildren = lib.filterAttrs(n: v:
            builtins.isAttrs v && (v.is_nested or false) && lib.hasPrefix "${prefix}." n
          ) (dataLib.extrasMetadata.${categoryName} or {});
          nestedList = lib.mapAttrsToList (childName: _childConfig:
            let
              shortName = lib.removePrefix "${prefix}." childName;
              nixName = builtins.replaceStrings ["_"] ["-"] shortName;
              childNode = node.${nixName} or {};
            in
              flattenExtras categoryName childName childNode
          ) metaChildren;
        in current ++ builtins.concatLists nestedList;

      processCategory = categoryName: categoryExtras:
        let
          flatUserExtras = builtins.concatLists (lib.mapAttrsToList (topName: topConfig:
            let
              normalizedName = builtins.replaceStrings ["-"] ["_"] topName;
            in
              flattenExtras categoryName normalizedName topConfig
          ) categoryExtras);

          resolvedExtras = map (item:
            let
              configPath = [ categoryName item.name ];
              metadata = lib.attrByPath configPath null dataLib.extrasMetadata;
            in
              if metadata != null then {
                inherit (metadata) name category import;
                inherit (item) config;
                hasConfig = item.config != "";
              } else
                null
          ) flatUserExtras;
        in builtins.filter (x: x != null) resolvedExtras;

      allCategories = lib.mapAttrsToList processCategory extrasConfig;
    in
      lib.filter (x: x != null) (lib.flatten allCategories);

  # Get list of enabled extras
  enabledExtras = if cfg.enable then getEnabledExtras (cfg.extras or {}) else [];

  # Enabled extra identifiers (category.name) for downstream tooling
  enabledExtraNames = map (extra: "${extra.category}.${extra.name}") enabledExtras;

  # LazyVim picks one extra per group (picker, cmp, explorer, TypeScript LSP)
  # in register_defaults (lazyvim/config/init.lua): vim.g.lazyvim_<group> if
  # set, else the first enabled option, else a default that depends on the
  # install version recorded in lazyvim.json. The module makes that choice
  # here, builds the chosen extra's plugins, tools and parsers, and pins it
  # with vim.g so LazyVim loads what Nix built. LazyVim's default options
  # reset picker and cmp to "auto", so the values are set right after those
  # (User LazyVimOptionsDefaults) and before the user's own options.lua.
  # A group with a parent only applies when the parent extra is enabled.
  defaultExtraGroups = [
    { name = "picker"; label = "picker"; options = [
        { extra = "editor.snacks_picker"; value = "snacks"; }
        { extra = "editor.fzf"; value = "fzf"; }
        { extra = "editor.telescope"; value = "telescope"; }
      ]; }
    { name = "cmp"; label = "completion engine"; options = [
        { extra = "coding.blink"; value = "blink.cmp"; }
        { extra = "coding.nvim-cmp"; value = "nvim-cmp"; }
      ]; }
    { name = "explorer"; label = "file explorer"; options = [
        { extra = "editor.snacks_explorer"; value = "snacks"; }
        { extra = "editor.neo-tree"; value = "neo-tree"; }
      ]; }
    { name = "ts_lsp"; label = "TypeScript LSP"; parent = "lang.typescript"; options = [
        { extra = "lang.typescript.vtsls"; value = "vtsls"; }
        { extra = "lang.typescript.tsc"; value = "tsc"; }
      ]; }
  ];
  chosenDefaultExtras = lib.concatMap (group:
    let
      parentEnabled = !(group ? parent) || builtins.elem group.parent enabledExtraNames;
      enabledOptions = lib.filter (o: builtins.elem o.extra enabledExtraNames) group.options;
      chosen = if enabledOptions != [ ] then builtins.head enabledOptions else builtins.head group.options;
    in
      lib.optional parentEnabled (chosen // {
        inherit (group) name label;
        implicit = enabledOptions == [ ];
        inherit (group) options;
      })
  ) defaultExtraGroups;
  implicitDefaultExtras = map (c: c.extra) (lib.filter (c: c.implicit) chosenDefaultExtras);
  # Nix config is the source of truth: an option picked with :LazyExtras
  # (lazyvim.json) instead is not built by Nix, so the pin still applies and
  # a warning names the module option to enable instead.
  extraOptionPath = extra: "programs.lazyvim.extras.${builtins.replaceStrings [ "_" ] [ "-" ] extra}.enable";
  defaultExtrasLua = ''
    -- [NIX] Pin LazyVim's default extras to the ones lazyvim-nix built
    vim.api.nvim_create_autocmd("User", {
      pattern = "LazyVimOptionsDefaults",
      once = true,
      callback = function()
        local picked = {}
        local json = vim.g.lazyvim_json or (vim.fn.stdpath("config") .. "/lazyvim.json")
        local file = io.open(json, "r")
        if file then
          local ok, data = pcall(vim.json.decode, file:read("*a"))
          file:close()
          for _, extra in ipairs(ok and type(data) == "table" and type(data.extras) == "table" and data.extras or {}) do
            picked[extra] = true
          end
        end
        for _, group in ipairs({
    ${lib.concatMapStrings (c: "      { name = \"${c.name}\", label = \"${c.label}\", value = \"${c.value}\", built = \"${c.extra}\", options = {\n${lib.concatMapStrings (o: "        { extra = \"${o.extra}\", option = \"${extraOptionPath o.extra}\", nix = ${lib.boolToString (builtins.elem o.extra enabledExtraNames)} },\n") c.options}      } },\n") chosenDefaultExtras}    }) do
          vim.g["lazyvim_" .. group.name] = group.value
          for _, o in ipairs(group.options) do
            -- Options already enabled in Nix are a Nix choice, not a conflict
            if o.extra ~= group.built and not o.nix and picked["lazyvim.plugins.extras." .. o.extra] then
              vim.notify(
                ("`%s` was enabled with :LazyExtras, but lazyvim-nix builds `%s` for the %s.\nSet `%s = true` in your Nix config to use it."):format(
                  o.extra, group.built, group.label, o.option
                ),
                vim.log.levels.WARN,
                { title = "lazyvim-nix" }
              )
            end
          end
        end
      end,
    })

  '';

  # Extras LazyVim will load: the enabled ones plus the defaults it imports
  activeExtraNames = enabledExtraNames ++ implicitDefaultExtras;

  # Derive automatic treesitter parsers
  automaticTreesitterParsers = treesitterLib.automaticTreesitterParsers cfg activeExtraNames;

  # Calculate system dependencies
  systemPackages = dependenciesLib.systemPackages cfg activeExtraNames;

  # Scan user plugins from configFiles, pinned by its lazy-lock.json (if any).
  # Plugins already provided by LazyVim core or enabled extras keep LazyVim's pin.
  userPlugins = if cfg.enable && cfg.configFiles != null then
    let
      lazyvimNames = map (p: p.name) (corePlugins ++ extrasPlugins);
      scanned = builtins.filter (p: !(builtins.elem p.name lazyvimNames))
        (fileLib.scanUserPlugins cfg.configFiles);
    in
      fileLib.applyLazyLock (fileLib.readLazyLock cfg.configFiles) scanned
  else [];

  # Filter plugins by category: only build core plugins by default
  corePlugins = builtins.filter (p: p.is_core or false) (dataLib.pluginData.plugins or []);

  # Get plugins from enabled extras only
  extrasPlugins =
    let
      # Get list of enabled extras files (e.g., ["extras.ai.copilot", "extras.lang.python"])
      enabledExtrasFiles = map (name: "extras.${name}") activeExtraNames;

      # Check if a plugin is needed by an enabled extra: the extra it was
      # first found in, or any other extra that also uses it
      isExtraEnabled = plugin:
        lib.any (file: builtins.elem file enabledExtrasFiles)
          ([ (plugin.source_file or "") ] ++ (plugin.extra_sources or [ ]));

      # Get all non-core plugins (i.e., extras plugins)
      allExtrasPlugins = builtins.filter (p: !(p.is_core or false)) (dataLib.pluginData.plugins or []);
    in
      # Only include extras that are enabled
      builtins.filter isExtraEnabled allExtrasPlugins;

  # Merge core plugins with enabled extras plugins and user plugins
  allPluginSpecs = corePlugins ++ extrasPlugins ++ userPlugins;

  # Resolve all plugins using the smart resolver
  resolvedPlugins = map (pluginLib.resolvePlugin cfg) allPluginSpecs;

  # Extract the resolved nvim-treesitter plugin for query file linking
  # Must come from the same resolved list to match the parser strategy
  resolvedTreesitterPlugin =
    let
      tsPlugins = lib.zipListsWith (spec: plugin:
        if spec.name == "nvim-treesitter/nvim-treesitter" then plugin else null
      ) allPluginSpecs resolvedPlugins;
      found = lib.findFirst (p: p != null) null tsPlugins;
    in
      if found != null then found else pkgs.vimPlugins.nvim-treesitter;

  # The resolved lazy.nvim, loaded directly by the generated init.lua
  resolvedLazyPlugin =
    let
      lazyPlugins = lib.zipListsWith (spec: plugin:
        if spec.name == "folke/lazy.nvim" then plugin else null
      ) allPluginSpecs resolvedPlugins;
      found = lib.findFirst (p: p != null) null lazyPlugins;
    in
      if found != null then found else pkgs.vimPlugins.lazy-nvim;

  # Create the dev path with proper symlinks
  devPath = devPathLib.createDevPath allPluginSpecs resolvedPlugins;

  # Generate dev plugin specs for available plugins
  availableDevSpecs = devPathLib.generateDevPluginSpecs devPathLib allPluginSpecs resolvedPlugins;

  # Generate extras import statements
  extrasImportSpecs = configLib.extrasImportSpecs enabledExtras;

  # Treesitter parsers must match the queries of the installed nvim-treesitter.
  # - "latest": build parsers from the manifest of LazyVim's pinned nvim-treesitter
  # - "nixpkgs": nixpkgs' parsers only fit nixpkgs' nvim-treesitter. When
  #   nvim-treesitter is built from LazyVim's pin instead (nixpkgs' rev differs),
  #   build the parsers from that pin's manifest too.
  treesitterFromNixpkgs =
    resolvedTreesitterPlugin.outPath == pkgs.vimPlugins.nvim-treesitter.outPath;

  treesitterGrammars =
    if cfg.pluginSource == "latest" then
      treesitterLib.treesitterGrammarsFromSource automaticTreesitterParsers
    else if treesitterFromNixpkgs then
      treesitterLib.treesitterGrammars automaticTreesitterParsers
    else
      treesitterLib.treesitterGrammarsForPinnedQueries automaticTreesitterParsers;

  # Filter queries to only include languages with installed parsers (plus
  # virtual base directories needed for `; inherits:` resolution). Without
  # filtering, nvim-treesitter's health check considers every language with a
  # query directory as "installed" and tries to validate its queries against a
  # parser that may not exist, producing thousands of false errors.
  filteredQueries = pkgs.runCommand "treesitter-queries" {} ''
    mkdir -p $out
    querySrc="${resolvedTreesitterPlugin}/runtime/queries"
    parserDir="${treesitterGrammars}/parser"

    # Link query directories for each installed parser
    for parser_so in "$parserDir"/*.so; do
      lang="$(basename "$parser_so" .so)"
      if [ -d "$querySrc/$lang" ]; then
        ln -s "$querySrc/$lang" "$out/$lang"
      fi
    done

    # Transitively add query directories referenced by ; inherits: directives
    changed=1
    while [ "$changed" -eq 1 ]; do
      changed=0
      for linked_dir in "$out"/*/; do
        [ -d "$linked_dir" ] || continue
        for scm in "$linked_dir"/*.scm; do
          [ -f "$scm" ] || continue
          while IFS= read -r inherit; do
            if [ -n "$inherit" ] && [ -d "$querySrc/$inherit" ] && [ ! -e "$out/$inherit" ]; then
              ln -s "$querySrc/$inherit" "$out/$inherit"
              changed=1
            fi
          done < <(grep '^; inherits:' "$scm" | sed 's/^; inherits: *//' | tr ',' '\n' | tr -d ' ')
        done
      done
    done
  '';

  # Generate lazy.nvim configuration by patching the official LazyVim starter
  lazyConfig = configLib.lazyConfig {
    inherit (dataLib) starterLua;
    inherit (dataLib) starterVersion;
    inherit devPath extrasImportSpecs availableDevSpecs;
    lazyNvimPath = "${resolvedLazyPlugin}";
  };

  # Generate extras config override files
  extrasConfigFiles = configLib.extrasConfigFiles enabledExtras cfg.appName;

  # Scan config files if provided
  scannedFiles = fileLib.scanConfigFiles cfg.configFiles cfg.appName;

  # Detect conflicts and ensure no conflicts exist
  conflictChecks = fileLib.detectConflicts cfg scannedFiles;

in {
  # Import module options
  options.programs.lazyvim = import ./options.nix { inherit lib dataLib; };

  config = mkIf cfg.enable {
    # Force evaluation of conflict checks (this will throw if conflicts exist)
    _module.args._conflictCheck = conflictChecks;

    # Ensure neovim is enabled
    programs.neovim = {
      enable = true;
      package = pkgs.neovim-unwrapped;

      withNodeJs = true;
      withPython3 = true;
      withRuby = false;

      # Add all required packages
      extraPackages = cfg.extraPackages ++ systemPackages;

      # Add lazy.nvim as a plugin
      plugins = [ pkgs.vimPlugins.lazy-nvim ];
    };

    # Link treesitter parsers to the correct data directory
    # nvim-treesitter expects parsers at stdpath('data')/site/parser
    xdg.dataFile = {
      "${cfg.appName}/site/parser" = mkIf (automaticTreesitterParsers != []) {
        source = "${treesitterGrammars}/parser";
      };
      "${cfg.appName}/site/queries" = mkIf (automaticTreesitterParsers != []) {
        source = "${filteredQueries}";
      };
    };

    # Create LazyVim configuration
    xdg.configFile = {
      "${cfg.appName}/init.lua".text = defaultExtrasLua + lazyConfig;

      # LazyVim config files - use configFiles if available, otherwise use string options
      "${cfg.appName}/lua/config/autocmds.lua" = mkIf (
        scannedFiles.configFiles ? autocmds || cfg.config.autocmds != ""
      ) (
        if scannedFiles.configFiles ? autocmds then
          { source = scannedFiles.configFiles.autocmds.file; }
        else
          {
            text = ''
              -- User autocmds configured via Nix
              ${cfg.config.autocmds}
            '';
          }
      );

      "${cfg.appName}/lua/config/keymaps.lua" = mkIf (
        scannedFiles.configFiles ? keymaps || cfg.config.keymaps != ""
      ) (
        if scannedFiles.configFiles ? keymaps then
          { source = scannedFiles.configFiles.keymaps.file; }
        else
          {
            text = ''
              -- User keymaps configured via Nix
              ${cfg.config.keymaps}
            '';
          }
      );

      "${cfg.appName}/lua/config/options.lua" = mkIf (
        scannedFiles.configFiles ? options || cfg.config.options != ""
      ) (
        if scannedFiles.configFiles ? options then
          { source = scannedFiles.configFiles.options.file; }
        else
          {
            text = ''
              -- User options configured via Nix
              ${cfg.config.options}
            '';
          }
      );

    }
    # Generate plugin configuration files from both sources
    // (lib.mapAttrs' (name: content:
      lib.nameValuePair "${cfg.appName}/lua/plugins/${name}.lua" {
        text = ''
          -- Plugin configuration for ${name} (configured via Nix)
          ${content}
        '';
      }
    ) cfg.plugins)
    # Add plugin files from configFiles
    // (lib.mapAttrs' (name: fileInfo:
      lib.nameValuePair fileInfo.targetPath {
        source = fileInfo.file;
      }
    ) scannedFiles.pluginFiles)
    # Add runtime files from configFiles (after/, snippets/, queries/, ...)
    // (lib.mapAttrs' (name: fileInfo:
      lib.nameValuePair fileInfo.targetPath {
        source = fileInfo.file;
      }
    ) scannedFiles.runtimeFiles)
    # Generate extras config override files
    // extrasConfigFiles
    # Add default plugin file when no plugins are defined to prevent LazyVim error
    // (
      let
        hasUserPlugins = cfg.plugins != {} || scannedFiles.pluginFiles != {};
      in
        optionalAttrs (!hasUserPlugins) {
          "${cfg.appName}/lua/plugins/_lazyvim_nix_default.lua" = {
            text = ''
              -- Default plugin specification to ensure plugins directory is valid
              -- This prevents "No specs found for module 'plugins'" error
              return {}
            '';
          };
        }
    )
    # Disable LazyVim's runtime treesitter installer - Nix provides pre-built parsers
    // {
      "${cfg.appName}/lua/plugins/_lazyvim_nix_treesitter.lua" = {
        text = ''
          -- [NIX] Treesitter parsers are pre-built by Nix and linked into
          -- stdpath("data")/site. LazyVim's runtime installer needs the
          -- tree-sitter CLI and a C compiler, and would try to write into the
          -- read-only parser directory, so replace it with a clear message.
          --
          -- LazyDone fires before any LazyFile/VeryLazy plugin loads, so the
          -- overrides are in place before LazyVim's treesitter config runs.
          vim.api.nvim_create_autocmd("User", {
            pattern = "LazyDone",
            once = true,
            callback = function()
              local ok, ts = pcall(require, "lazyvim.util.treesitter")
              if not ok or not ts then
                return
              end
              -- Healthcheck: parsers come from Nix, so requirements are met
              ts.check = function()
                return true, { ["nix"] = true }
              end
              -- Called by LazyVim when ensure_installed parsers are missing
              ts.build = function()
                local plugin = require("lazy.core.config").plugins["nvim-treesitter"]
                local opts = plugin and require("lazy.core.plugin").values(plugin, "opts", false) or {}
                local missing = vim.tbl_filter(function(lang)
                  return not ts.have(lang)
                end, opts.ensure_installed or {})
                if #missing == 0 then
                  return
                end
                vim.notify(
                  table.concat({
                    "Treesitter parsers are managed by Nix; runtime installation is disabled.",
                    "",
                    "Missing parsers: `" .. table.concat(missing, "`, `") .. "`",
                    "",
                    "Add them to `programs.lazyvim.treesitterParsers` or enable the corresponding extra.",
                  }, "\n"),
                  vim.log.levels.WARN,
                  { title = "lazyvim-nix" }
                )
              end
            end,
          })
          return {}
        '';
      };
    };

    # vim.loader (enabled by lazy.nvim) keys bytecode by the symlink path and
    # validates it with (size, mtime) of the resolved target only. Every
    # /nix/store file has mtime 1, so a rebuilt Lua file of the same byte
    # length (e.g. different store hashes) is served from stale bytecode.
    # Drop the cached *.luac files on every switch. The luac/ directory itself
    # must stay: vim.loader creates it once at startup and writes cache files
    # without mkdir, so removing it would break a running Neovim.
    home.activation.lazyvimClearLuacCache = lib.hm.dag.entryAfter [ "linkGeneration" ] ''
      lazyvim_luac_dir="''${XDG_CACHE_HOME:-${config.xdg.cacheHome}}/${cfg.appName}/luac"
      if [ -d "$lazyvim_luac_dir" ]; then
        run ${pkgs.findutils}/bin/find "$lazyvim_luac_dir" -maxdepth 1 -type f -name '*.luac' -delete
      fi
      unset lazyvim_luac_dir
    '';
  };
}
