# End-to-end checks: build real home-manager configurations that use the
# lazyvim module, then start Neovim headless against the generated files and
# run check.lua. Exposed as flake checks (`nix flake check`).
{ pkgs }:

let
  inherit (pkgs) lib;

  # home-manager is pinned here instead of being a flake input so that users
  # of this flake don't get it added to their lock files.
  home-manager = builtins.fetchTarball {
    url = "https://github.com/nix-community/home-manager/archive/0b24159c6be524bdfa9f757e679c3d3f35cae85e.tar.gz";
    sha256 = "0j3fcj44w7rmkza2iyd0fizm0x7fvzpkr200g2i191bgbna9n1q4";
  };

  mkHome = lazyvimConfig:
    import "${home-manager}/modules" {
      inherit pkgs;
      configuration = {
        imports = [ ../../../nix/module.nix ];
        home = {
          username = "e2e";
          homeDirectory = "/home/e2e";
          stateVersion = "25.11";
          enableNixpkgsReleaseCheck = false;
        };
        programs.lazyvim = { enable = true; } // lazyvimConfig;
      };
    };

  mkCheck = name: lazyvimConfig:
    let
      hm = mkHome lazyvimConfig;
      inherit (hm.config.programs.lazyvim) appName;
      nvim = hm.config.programs.neovim.finalPackage;
    in
    pkgs.runCommand "lazyvim-e2e-${name}" { } ''
      export HOME="$TMPDIR/home"
      export XDG_CONFIG_HOME="$HOME/.config"
      export XDG_DATA_HOME="$HOME/.local/share"
      export XDG_STATE_HOME="$HOME/.local/state"
      export XDG_CACHE_HOME="$HOME/.cache"
      export NVIM_APPNAME="${appName}"
      mkdir -p "$HOME"

      # Lay out the generated home directory. Directories are copied so they
      # are writable (lazy.nvim writes lazy-lock.json); files stay symlinks
      # into the store, as they are after a real activation.
      cp -r --no-preserve=mode ${hm.config.home-files}/. "$HOME/"

      # Run the check once startup is complete: this VimEnter autocmd is
      # defined before init.lua, so it schedules the script to run after the
      # VimEnter handlers of LazyVim, plugins and the user's config. A hang
      # fails after 5 minutes (SIGKILL 10s later) instead of holding the build.
      ${lib.optionalString (builtins.pathExists (./profiles + "/${name}.lua")) ''
        export E2E_PROFILE_CHECK=${./profiles + "/${name}.lua"}
      ''}
      status=0
      timeout -k 10 300 ${nvim}/bin/nvim --headless \
        --cmd "autocmd VimEnter * ++once lua vim.schedule(function() local ok, err = pcall(dofile, [[${./check.lua}]]) if not ok then io.stderr:write('check.lua failed: ' .. tostring(err) .. '\n') vim.cmd('cquit 2') end end)" \
        > "$TMPDIR/stdout" 2> "$TMPDIR/stderr" || status=$?

      cat "$TMPDIR/stdout"
      if [ -s "$TMPDIR/stderr" ]; then
        echo "--- stderr ---"
        cat "$TMPDIR/stderr"
      fi

      if [ "$status" -eq 124 ] || [ "$status" -eq 137 ]; then
        echo "e2e ${name}: neovim timed out or was killed (status $status)"
        exit 1
      fi
      if [ "$status" -ne 0 ]; then
        echo "e2e ${name}: neovim exited with status $status"
        exit 1
      fi
      # Error forms only (headless Neovim also prints warnings and info here).
      # Messages are not always newline-separated on stderr, so the common
      # forms are matched anywhere, not only at the start of a line.
      if grep -qE '(^|[^[:alnum:]])E[0-9]+: |^Error|Error in |Error executing|Error detected while processing|stack traceback' "$TMPDIR/stderr"; then
        echo "e2e ${name}: errors on stderr"
        exit 1
      fi
      if ! grep -q 'e2e: all checks passed' "$TMPDIR/stdout"; then
        echo "e2e ${name}: check script did not complete"
        exit 1
      fi

      touch $out
    '';

  profiles = {
    # Out-of-the-box setup: no options besides enable.
    default = { };

    # A typical setup with language extras, their tools, extra parsers and an
    # inline config override.
    extras = {
      extras = {
        lang = {
          nix = { enable = true; installDependencies = true; };
          python = { enable = true; installDependencies = true; };
          rust = { enable = true; installDependencies = true; };
          go.enable = true;
          typescript.enable = true;
          json.enable = true;
          markdown.enable = true;
          yaml.enable = true;
        };
        coding.yanky = {
          enable = true;
          config = ''
            return {
              "gbprod/yanky.nvim",
              opts = { highlight = { timer = 300 } },
            }
          '';
        };
        editor = {
          dial.enable = true;
          fzf.enable = true;
          harpoon2.enable = true;
          mini-files.enable = true;
        };
        lsp.neoconf.enable = true;
        dap.core.enable = true;
        test.core.enable = true;
        ui.mini-animate.enable = true;
        util.mini-hipatterns.enable = true;
      };
      treesitterParsers = with pkgs.vimPlugins.nvim-treesitter-parsers; [ zig ];
      config.options = ''
        vim.opt.relativenumber = false
      '';
    };

    # File-based configuration.
    config-files = {
      configFiles = ./config-files;
    };

    # Prefer nixpkgs plugin builds over pinned sources.
    nixpkgs = {
      pluginSource = "nixpkgs";
      extras.lang.nix.enable = true;
      extras.lang.python.enable = true;
    };
  };
in
lib.mapAttrs' (name: cfg: lib.nameValuePair "e2e-${name}" (mkCheck name cfg)) profiles
