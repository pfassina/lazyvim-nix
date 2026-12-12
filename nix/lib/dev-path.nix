# Dev path creation utilities for LazyVim Nix module
{ lib, pkgs, pluginMappings }:

rec {
  # Helper function to create dev path with proper symlinks for all plugins
  createDevPath = allPluginSpecs: allResolvedPlugins:
    let
      # Separate multi-module plugins from regular plugins
      pluginWithType = lib.zipListsWith (spec: plugin:
        if plugin != null then
          let
            mapping = pluginMappings.${spec.name} or null;
            isMultiModule = mapping != null && builtins.isAttrs mapping && mapping ? module;
          in {
            inherit spec;
            inherit plugin;
            inherit isMultiModule;
            linkNames = [ (getLinkPath spec.name) ]
              ++ lib.optional isMultiModule mapping.module;
          }
        else null
      ) allPluginSpecs allResolvedPlugins;

      # Filter out null entries
      validPlugins = lib.filter (p: p != null) pluginWithType;

      # Deduplicate multi-module plugins by module name
      deduplicatedPlugins =
        let
          # Group by link name
          grouped = lib.groupBy (p: p.linkName) (lib.concatMap
            (p: map (linkName: { inherit linkName; inherit (p) plugin; }) p.linkNames)
            validPlugins);
          # Take first entry for each unique link name
          deduplicated = lib.mapAttrsToList (linkName: plugins: lib.head plugins) grouped;
        in deduplicated;

      # Create symlink commands
      linkCommands = map (p: ''
        mkdir -p "$(dirname "$out/${p.linkName}")"
        ln -sfn ${p.plugin} "$out/${p.linkName}"
      '') deduplicatedPlugins;
    in
      pkgs.runCommand "lazyvim-dev-path" {} ''
        mkdir -p $out
        ${lib.concatStringsSep "\n" linkCommands}
      '';

  # Repository identity is independent of lazy.nvim's overridable plugin name.
  getLinkName = specName: lib.replaceStrings [ "/" ] [ "--" ] specName;

  # lazy.nvim maps a module path back to its plugin by the directory basename
  # (lazy.core.plugin.find), and only then loads a lazy plugin on require().
  # Nest the package under its repository name so the basename matches the
  # plugin name lazy.nvim derives from the URL.
  getLinkPath = specName:
    "${getLinkName specName}/${lib.last (lib.splitString "/" specName)}";

  # Generate dev plugin specs for available plugins
  generateDevPluginSpecs = self: allPluginSpecs: resolvedPlugins:
    let
      # nvim-treesitter is excluded here because the starter patcher injects a
      # dedicated spec for it (see starter-patcher.nix defaultTreesitterSpec).
      #
      # The specs are optional: they only point lazy.nvim at the Nix-built
      # copy. Whether a plugin is active is decided by LazyVim's and the
      # user's own specs, so a built dependency that LazyVim marks optional
      # (or one of an optional spec) is not force-enabled.
      devPluginSpecs = lib.zipListsWith (spec: plugin:
        if plugin != null &&
           spec.name != "nvim-treesitter/nvim-treesitter" then
          ''{ "${spec.name}", dev = true, pin = true, optional = true },''
        else
          null
      ) allPluginSpecs resolvedPlugins;

      # Filter out null entries
      availableDevSpecs = lib.filter (s: s != null) devPluginSpecs;
    in
      availableDevSpecs;
}
