{
  description = "A Nix flake for LazyVim that just works™";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
    flake-utils.url = "github:numtide/flake-utils";
  };

  outputs = { nixpkgs, flake-utils, ... }:
    let
      supportedSystems = [ "x86_64-linux" "aarch64-linux" "x86_64-darwin" "aarch64-darwin" ];
    in
    flake-utils.lib.eachSystem supportedSystems (system:
      let
        pkgs = nixpkgs.legacyPackages.${system};

        # Update lazy-lock.json for user plugins in a configFiles directory
        updateUserPlugins = pkgs.writeShellApplication {
          name = "update-user-plugins";
          runtimeInputs = with pkgs; [ git jq coreutils findutils gnugrep gawk ];
          runtimeEnv.LAZYVIM_PLUGINS_JSON = "${./data/plugins.json}";
          text = builtins.readFile ./scripts/update-user-plugins.sh;
        };
      in
      {
        packages.default = pkgs.writeShellScriptBin "lazyvim-update" ''
          ${pkgs.bash}/bin/bash ${./scripts/update-plugins.sh}
        '';

        packages.update-user-plugins = updateUserPlugins;

        apps.update-user-plugins = {
          type = "app";
          program = "${updateUserPlugins}/bin/update-user-plugins";
        };

        devShells.default = pkgs.mkShell {
          buildInputs = with pkgs; [
            neovim
            lua
            jq
            git
            ripgrep
            fd
            nix-prefetch-git
          ];
        };

        # Build real home-manager configurations and run Neovim against them
        checks = import ./test/e2e/home-manager { inherit pkgs; };
      })
    //
    {
      homeManagerModules.default = ./nix/module.nix;
      homeManagerModules.lazyvim = ./nix/module.nix;

      # Helpers for writing programs.lazyvim.plugins values as Nix attrsets
      lib = import ./nix/lib/lua-generation.nix { inherit (nixpkgs) lib; };

      overlays.default = final: _prev: {
        lazyvimPluginData = builtins.fromJSON (builtins.readFile ./data/plugins.json);
        lazyvimPluginMappings = builtins.fromJSON (builtins.readFile ./data/mappings.json);
        lazyvimExtrasMetadata = builtins.fromJSON (builtins.readFile ./data/extras.json);
        lazyvimDependencies = builtins.fromJSON (builtins.readFile ./data/dependencies.json);
        lazyvimOverrides = import ./nix/plugin-overrides.nix { pkgs = final; };
      };
    };
}
