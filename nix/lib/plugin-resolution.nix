# Plugin resolution and building utilities for LazyVim Nix module
{ lib, pkgs, pluginMappings, ignoreBuildNotifications ? false }:

let
  self = {
  # Plugins whose LazyVim spec has a native build step (compiled library,
  # downloaded binary, npm app). A plain source build skips that step and
  # lazy.nvim cannot run it inside the read-only store, so these always use
  # the nixpkgs derivation, which performs the build, when it exists.
  nativeBuildPlugins = [
    "L3MON4D3/LuaSnip"
    "iamcco/markdown-preview.nvim"
    "nvim-telescope/telescope-fzf-native.nvim"
    "saghen/blink.cmp"
    "yetone/avante.nvim"
  ];

  # Helper function to build a vim plugin from source
  buildVimPluginFromSource = pluginSpec:
    let
      owner = pluginSpec.owner or (builtins.elemAt (lib.splitString "/" pluginSpec.name) 0);
      repo = pluginSpec.repo or (builtins.elemAt (lib.splitString "/" pluginSpec.name) 1);
      versionInfo = pluginSpec.version_info or {};

      # Determine which version to build
      # Priority: lazyvim_version > tag > latest_version > commit
      rev = if versionInfo ? lazyvim_version && versionInfo.lazyvim_version != null && versionInfo.lazyvim_version != "*" then
              versionInfo.lazyvim_version
            else if versionInfo ? tag && versionInfo.tag != null then
              versionInfo.tag
            else if versionInfo ? latest_version && versionInfo.latest_version != null then
              versionInfo.latest_version
            else if versionInfo ? commit && versionInfo.commit != null && versionInfo.commit != "*" then
              versionInfo.commit
            else "HEAD";

      # SHA256 hash is required for fetchgit
      sha256 = versionInfo.sha256 or null;

      # Use source_url from plugin spec when available (e.g., Codeberg-hosted plugins)
      fetchUrl = pluginSpec.source_url or "https://github.com/${owner}/${repo}";

      # A full commit sha pins fetchGit by rev (pure-eval safe without a hash)
      isCommitSha = builtins.match "[0-9a-f]{40}" rev != null;
      branch = versionInfo.branch or null;

      # For latest/HEAD, use fetchGit which doesn't require a hash
      # For pinned versions with sha256, use fetchgit (content-addressed, immune to GitHub tarball regeneration)
      src = if rev == "HEAD" || sha256 == null then
        builtins.fetchGit ({
          url = fetchUrl;
          shallow = true;
        } // (
          if isCommitSha then
            { inherit rev; }
            // (if branch != null then { ref = branch; } else { allRefs = true; })
          else lib.optionalAttrs (rev != "HEAD") { ref = rev; }
        ))
      else
        pkgs.fetchgit {
          url = fetchUrl;
          inherit rev sha256;
          fetchSubmodules = false;
        };
    in
      if owner != null && repo != null then
        pkgs.vimUtils.buildVimPlugin {
          pname = repo;
          version = rev;
          inherit src;
          doCheck = false;  # Disable require checks that may fail
          meta = {
            description = "LazyVim plugin: ${pluginSpec.name}";
            homepage = fetchUrl;
          };
        }
      else
        null;

  # Helper function to resolve plugin names
  resolvePluginName = lazyName:
    let
      mapping = pluginMappings.${lazyName} or null;
    in
      if mapping == null then
        # Try automatic resolution with multiple patterns
        let
          parts = lib.splitString "/" lazyName;
          repoName = if lib.length parts == 2 then lib.elemAt parts 1 else lazyName;

          # Pattern 1: owner/name.nvim -> name-nvim (most common)
          pattern1 = if lib.hasSuffix ".nvim" repoName then
            "${lib.removeSuffix ".nvim" repoName}-nvim"
          else null;

          # Pattern 2: owner/name-nvim -> name-nvim
          pattern2 = if lib.hasSuffix "-nvim" repoName then
            repoName
          else null;

          # Pattern 3: owner/nvim-name -> nvim-name
          pattern3 = if lib.hasPrefix "nvim-" repoName then
            repoName
          else null;

          # Pattern 4: owner/name -> name as is when nixpkgs has it (e.g.
          # tpope/vim-fugitive -> vim-fugitive), else dashes to underscores
          pattern4 =
            if pkgs.vimPlugins ? ${repoName} then repoName
            else lib.replaceStrings ["-" "."] ["_" "_"] repoName;

          # Try patterns in order of preference
          nixName =
            if pattern1 != null then pattern1
            else if pattern2 != null then pattern2
            else if pattern3 != null then pattern3
            else pattern4;
        in nixName
      else if builtins.isString mapping then
        mapping
      else
        mapping.package;

  # Enhanced plugin resolver with version-aware strategy
  resolvePlugin = cfg: pluginSpec:
    let
      nixName = self.resolvePluginName pluginSpec.name;
      # A nixpkgs package that does not evaluate under the user's nixpkgs
      # (removed alias, unfree, broken, unsupported platform) counts as
      # unavailable. Looking it up can throw too, so all of it is guarded.
      nixPluginLookup = builtins.tryEval (
        let p = pkgs.vimPlugins.${nixName} or null;
        in if p == null then null else builtins.seq p.drvPath p
      );
      nixPlugin = if nixPluginLookup.success then nixPluginLookup.value else null;
      versionInfo = pluginSpec.version_info or {};

      # Extract version information
      lazyvimVersion = versionInfo.lazyvim_version or null;
      lazyvimVersionType = versionInfo.lazyvim_version_type or null;
      latestVersion = versionInfo.latest_version or null;
      tagVersion = versionInfo.tag or null;
      commitVersion = versionInfo.commit or null;
      nixpkgsVersion = if nixPlugin != null then
        nixPlugin.src.rev or nixPlugin.version or null
      else null;

      # Determine LazyVim-specified source requirements
      lazyvimRequiresBranch = lazyvimVersionType == "branch";
      lazyvimRequiresNoReleases = lazyvimVersion == false; # version = false

      # Determine target version based on LazyVim specifications
      # Priority: respect LazyVim's exact specifications first
      targetVersion = if (lazyvimVersion != null && lazyvimVersion != "*" && lazyvimVersion != false)
          || (lazyvimVersion == "*" && cfg.pluginSource == "nixpkgs")
        then lazyvimVersion
      else if tagVersion != null then
        tagVersion
      else if latestVersion != null then
        latestVersion
      else
        commitVersion;

      # Check if versions match (but respect LazyVim branch/version=false requirements)
      nixpkgsMatchesTarget =
        # Never use nixpkgs if LazyVim requires a specific branch
        if lazyvimRequiresBranch then false
        # Never use nixpkgs if LazyVim specifies version = false (no releases)
        else if lazyvimRequiresNoReleases then false
        # For other cases, check if versions match
        else targetVersion != null && nixpkgsVersion != null &&
             (targetVersion == nixpkgsVersion || targetVersion == "*");

      # User plugins pinned by lazy-lock.json follow the lock under "latest"
      userLocked = (pluginSpec.user_plugin or false) && commitVersion != null;

      # Decision logic based on strategy
      useNixpkgs =
        if builtins.elem pluginSpec.name self.nativeBuildPlugins && nixPlugin != null then
          true
        else if userLocked then
          cfg.pluginSource == "nixpkgs" && nixPlugin != null
        else if cfg.pluginSource == "latest" then
          # Strategy "latest": Follow LazyVim specifications exactly
          # Use nixpkgs only if it matches AND LazyVim doesn't require special handling
          nixpkgsMatchesTarget && !lazyvimRequiresBranch && !lazyvimRequiresNoReleases
        else  # cfg.pluginSource == "nixpkgs"
          # Strategy "nixpkgs": Prefer nixpkgs but respect LazyVim branch/version=false requirements
          if lazyvimRequiresBranch || lazyvimRequiresNoReleases then
            # LazyVim has specific source requirements, must build from source
            false
          else if targetVersion != null && targetVersion != "*" then
            # If we have a specific version, use nixpkgs only if it matches
            nixpkgsMatchesTarget
          else
            # No specific version required, use nixpkgs if available
            nixPlugin != null;

      # Build from source if we need a specific version not in nixpkgs
      needsSourceBuild = targetVersion != null && !useNixpkgs
        # Locked user plugins need no sha256: fetchGit is pinned by the commit.
        # Under "nixpkgs" this only triggers when nixpkgs lacks the plugin.
        && (versionInfo.sha256 or null != null || userLocked);

      # Build source plugin with the target version
      sourcePlugin = if needsSourceBuild then
        self.buildVimPluginFromSource pluginSpec
      else null;

      # Final plugin selection
      finalPlugin =
        if useNixpkgs && nixPlugin != null then
          nixPlugin
        else if sourcePlugin != null then
          sourcePlugin
        else if nixPlugin != null then
          nixPlugin  # Fallback to nixpkgs even if version doesn't match
        else
          null;

      # Enhanced debug trace
      debugTrace =
        if ignoreBuildNotifications then (x: x)
        else if builtins.elem pluginSpec.name ["LazyVim/LazyVim" "folke/lazy.nvim"] then
          builtins.trace "${pluginSpec.name}: Using ${
            if useNixpkgs then "nixpkgs (${if nixpkgsVersion != null then nixpkgsVersion else "unknown"})"
            else if sourcePlugin != null then "source (${if targetVersion != null then targetVersion else "latest"})"
            else "fallback nixpkgs"
          }"
        else
          (x: x);
    in
      debugTrace (
        if finalPlugin == null then
          if ignoreBuildNotifications then null
          else builtins.trace "Warning: Could not resolve plugin ${pluginSpec.name}" null
        else
          finalPlugin
      );
  };
in
  self