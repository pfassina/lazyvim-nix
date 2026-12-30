#!/usr/bin/env lua

-- LazyVim Dependencies Extractor
-- Creates a dependencies file with tools, runtimes, and nixpkgs mappings

local extras_scan = require("lib.extras_scan")
local verify_enabled = os.getenv("VERIFY_NIXPKGS_PACKAGES") == "1"

-- Bump when the tool extraction rules change, to invalidate cached tool lists
local TOOLS_CACHE_VERSION = "v2"

local function read_file(path)
    local file = io.open(path, "r")
    if not file then
        return nil
    end
    local content = file:read("*all")
    file:close()
    return content
end

-- Language identifiers and config keys that should NOT be treated as system dependencies
local EXCLUDED_IDENTIFIERS = {
    -- Language names
    "angular", "astro", "bash", "c", "c_sharp", "clojure", "cmake", "cpp", "css", "dart",
    "dockerfile", "eex", "elixir", "elm", "erlang", "fsharp", "go", "graphql", "haskell",
    "hcl", "heex", "html", "java", "javascript", "jsdoc", "json", "json5", "jsonc", "julia",
    "kotlin", "latex", "lua", "luadoc", "luap", "markdown", "markdown_inline", "ninja", "nix",
    "nu", "nushell", "ocaml", "php", "python", "query", "r", "rasi", "regex", "rego", "rnoweb",
    "ron", "rst", "ruby", "rust", "scala", "scss", "sql", "svelte", "thrift", "toml", "tsx",
    "typescript", "typst", "vim", "vimdoc", "vue", "xml", "yaml", "zig", "twig", "solidity",

    -- Not installed for an extra: alternatives LazyVim only enables for a
    -- non-default vim.g.lazyvim_* choice (add them to extraPackages when you
    -- pick one), tools whose nixpkgs package is unfree (it would fail to
    -- evaluate without allowUnfree), and names that are not executables
    "solargraph", "standardrb", "phpactor", "bacon_ls", "ruff_lsp",
    "intelephense", "packer_fmt", "terraform_fmt", "terraform_validate",
    "credo",

    -- Configuration keys and internal identifiers
    "FileType", "RUFF_TRACE", "arguments", "before_init", "buf_name", "capabilities", "chrome",
    "cmd", "cmd_env", "codelenses", "command", "completionmode", "copilot", "count", "desc", "diagnostics",
    "diff", "dynamicRegistration", "ember", "enabled", "file_name", "filter", "filetypes", "filetypes_exclude",
    "fixKind", "foldingRange", "gc_details", "generate", "git_config", "git_rebase", "gitattributes", "gitcommit",
    "gitignore", "glimmer", "glimmer_javascript", "glimmer_typescript", "gomod", "gosum", "gowork",
    "http", "init_options", "keys", "lineFoldingOnly", "lint", "lsp", "markers", "missingrefs", "mode",
    "msedge", "node", "null-ls", "nvimtools/none-ls.nvim", "params", "printf", "regenerate_cgo", "root_dir",
    "root_markers", "run_govulncheck", "schemas", "semanticTokens", "settings", "silent", "test",
    "textDocument", "tidy", "title", "upgrade_dependency", "vendor", "workingDirectories", "bibtex"
}

-- Create lookup table for faster exclusion checks
local excluded_lookup = {}
for _, item in ipairs(EXCLUDED_IDENTIFIERS) do
    excluded_lookup[item] = true
end

-- Check if a tool name should be excluded
local function should_exclude_tool(tool_name)
    -- Never exclude known core LazyVim tools
    local core_tools = {"git", "rg", "fd", "fdfind", "lazygit", "fzf", "curl"}
    for _, core_tool in ipairs(core_tools) do
        if tool_name == core_tool then
            return false
        end
    end

    return excluded_lookup[tool_name] or
           tool_name:match("^%u+$") or  -- All caps (like RUFF_TRACE)
           tool_name:match("^[a-z_]+$") and #tool_name < 3  -- Very short generic names (only 1-2 chars)
end

-- Extract dependencies from LazyVim health.lua
local function extract_core_dependencies(lazyvim_path)
    local health_path = lazyvim_path .. "/lua/lazyvim/health.lua"
    local content = read_file(health_path)

    if not content then
        print("Warning: Could not read LazyVim health.lua")
        return {}
    end

    local dependencies = {}

    -- Look for the dependency list in health.lua - LazyVim specific pattern
    -- Line looks like: for _, cmd in ipairs({ "git", "rg", { "fd", "fdfind" }, "lazygit", "fzf", "curl" }) do
    local deps_pattern = 'ipairs%s*%(%s*{%s*(.-)%s*}%s*%)'
    local deps_list = content:match(deps_pattern)

    if deps_list then
        print("Found dependency list: " .. deps_list:sub(1, 100) .. "...")

        -- First pass: extract all individual quoted strings
        for dep in deps_list:gmatch('"([^"]+)"') do
            if not should_exclude_tool(dep) then
                table.insert(dependencies, dep)
            end
        end

        -- Remove duplicates (since alternatives like "fd", "fdfind" both get added)
        local unique_deps = {}
        local seen = {}
        for _, dep in ipairs(dependencies) do
            if not seen[dep] then
                seen[dep] = true
                table.insert(unique_deps, dep)
            end
        end
        dependencies = unique_deps

        print("Extracted individual dependencies: " .. table.concat(dependencies, ", "))
    end

    -- Fallback: manual list based on known LazyVim dependencies
    if #dependencies == 0 then
        print("Warning: Could not parse dependencies from health.lua, using fallback")
        dependencies = { "git", "rg", "fd", "lazygit", "fzf", "curl" }
    end

    print(string.format("Extracted %d core dependencies from LazyVim health.lua", #dependencies))
    return dependencies
end

-- Extract executable checks from a Lua file
local function extract_executables_from_content(content, relative_path)
    if not content then
        return {}
    end

    local executables = {}

    -- Pattern 1: vim.fn.executable("command") == 1
    for executable in content:gmatch('vim%.fn%.executable%s*%(%s*"([^"]+)"%s*%)%s*==%s*1') do
        if not should_exclude_tool(executable) then
            table.insert(executables, executable)
        end
    end

    -- Pattern 2: vim.fn.executable('command') == 1
    for executable in content:gmatch("vim%.fn%.executable%s*%(%s*'([^']+)'%s*%)%s*==%s*1") do
        if not should_exclude_tool(executable) then
            table.insert(executables, executable)
        end
    end

    -- Pattern 3: if vim.fn.executable("command")
    for executable in content:gmatch('if%s+vim%.fn%.executable%s*%(%s*"([^"]+)"%s*%)') do
        if not should_exclude_tool(executable) then
            table.insert(executables, executable)
        end
    end

    -- Remove duplicates
    local unique_executables = {}
    local seen = {}
    for _, exec in ipairs(executables) do
        if not seen[exec] then
            seen[exec] = true
            table.insert(unique_executables, exec)
        end
    end

    if #unique_executables > 0 then
        print(string.format("  Found %d executables in %s: %s",
                          #unique_executables, relative_path, table.concat(unique_executables, ", ")))
    end

    return unique_executables
end

-- Split a Lua table constructor "{...}" into its top-level entries. Nested
-- tables are replaced by placeholders first, so keys inside them (keys, settings,
-- ...) are never mistaken for entries. Returns `named` ({ key, body } for
-- `key = { ... }` entries) and `bodies` (every top-level nested table, keyed or not).
local function table_entries(block)
    local bodies = {}
    local flat = block:sub(2, -2):gsub("%b{}", function(body)
        table.insert(bodies, body)
        return "{#" .. #bodies .. "}"
    end)

    local named = {}
    for key, index in flat:gmatch("([%a_][%w_]*)%s*=%s*{#(%d+)}") do
        table.insert(named, { key = key, body = bodies[tonumber(index)] })
    end
    return named, bodies, flat
end

-- Tool names in conform's formatters_by_ft / nvim-lint's linters_by_ft:
-- the positional strings of each filetype list, not option values such as
-- `lsp_format = "prefer"` or bracketed filetype keys such as ["markdown.mdx"]
local function extract_by_ft_tools(block)
    local tools = {}
    local _, bodies = table_entries(block)
    for _, list in ipairs(bodies) do
        local _, _, flat = table_entries(list)
        flat = flat:gsub('[%a_][%w_]*%s*=%s*"[^"]*"', "")
        for tool in flat:gmatch('"([^"]+)"') do
            table.insert(tools, tool)
        end
    end
    return tools
end

-- Extract configured tools (LSP servers, formatters, etc.) from file content
local function extract_configured_tools(file_content)
    local tools = {}

    -- LSP servers: the top-level keys of nvim-lspconfig's `servers` table.
    -- Servers LazyVim turns off with a literal `enabled = false` (e.g.
    -- rust_analyzer, which rustaceanvim starts itself) are skipped.
    for servers_block in file_content:gmatch("servers%s*=%s*(%b{})") do
        for _, server in ipairs(table_entries(servers_block)) do
            local _, _, settings = table_entries(server.body)
            local disabled = settings:match("enabled%s*=%s*false") ~= nil
            if not disabled and not should_exclude_tool(server.key) then
                table.insert(tools, server.key)
            end
        end
    end

    -- Formatters (conform.nvim) and linters (nvim-lint)
    for _, field in ipairs({ "formatters_by_ft", "linters_by_ft" }) do
        for block in file_content:gmatch(field .. "%s*=%s*(%b{})") do
            for _, tool in ipairs(extract_by_ft_tools(block)) do
                if not should_exclude_tool(tool) then
                    table.insert(tools, tool)
                end
            end
        end
    end

    -- Extract Mason ensure_installed
    for ensure_block in file_content:gmatch('ensure_installed[^{]*{([^}]*)}') do
        for tool in ensure_block:gmatch('"([^"]+)"') do
            if not should_exclude_tool(tool) then
                table.insert(tools, tool)
            end
        end
    end

    -- Extract from table.insert patterns
    for tool in file_content:gmatch('table%.insert%(opts%.ensure_installed,%s*"([^"]+)"') do
        if not should_exclude_tool(tool) then
            table.insert(tools, tool)
        end
    end

    return tools
end

-- Scan LazyVim extras directory for dependencies
local function extract_extra_dependencies(lazyvim_path, extras_entries, cache_ops)
    local extras_deps = {}
    extras_entries = extras_entries or extras_scan.collect(lazyvim_path)

    print("=== Scanning LazyVim extras for dependencies ===")

    for _, entry in ipairs(extras_entries) do
        local relative_path = entry.relative
        local extra_name = entry.module
        local file_content = entry.content

        -- Cached tool lists are keyed by file hash and extractor version, so
        -- a change to the extraction rules re-scans every extra
        local cache_key = entry.hash and (entry.hash .. "-" .. TOOLS_CACHE_VERSION)

        local cached = nil
        if cache_ops and cache_key and cache_ops.get_tools then
            cached = cache_ops.get_tools(cache_key)
        end

        if cached then
            extras_deps[extra_name] = cached
            print(string.format("  Using cached tools for %s", relative_path))
        else
            local executables = extract_executables_from_content(file_content, relative_path)
            local configured_tools = extract_configured_tools(file_content)

            if #executables > 0 or #configured_tools > 0 then
                local all_tools = {}
                for _, tool in ipairs(executables) do
                    table.insert(all_tools, tool)
                end
                for _, tool in ipairs(configured_tools) do
                    table.insert(all_tools, tool)
                end

                local unique_tools = {}
                local seen = {}
                for _, tool in ipairs(all_tools) do
                    if not seen[tool] then
                        seen[tool] = true
                        table.insert(unique_tools, tool)
                    end
                end

                if #unique_tools > 0 then
                    extras_deps[extra_name] = unique_tools
                    local preview = table.concat(unique_tools, ", ")
                    print(string.format("  Found %d tools in %s: %s",
                        #unique_tools,
                        relative_path,
                        preview:sub(1, 60) .. (preview:len() > 60 and "..." or "")))

                    if cache_ops and cache_key and cache_ops.store_tools then
                        cache_ops.store_tools(cache_key, unique_tools)
                    end
                end
            end
        end
    end

    local total_extras = 0
    for _ in pairs(extras_deps) do
        total_extras = total_extras + 1
    end
    print(string.format("Found tools in %d LazyVim extras", total_extras))

    return extras_deps
end

-- Get unique list of all tools from extracted dependencies
local function get_all_tools(core_deps, extra_deps)
    local all_tools = {}
    local seen = {}

    -- Add core dependencies
    for _, tool in ipairs(core_deps) do
        if not seen[tool] then
            seen[tool] = true
            table.insert(all_tools, tool)
        end
    end

    -- Add tools from extras
    for _, tools in pairs(extra_deps) do
        for _, tool in ipairs(tools) do
            if not seen[tool] then
                seen[tool] = true
                table.insert(all_tools, tool)
            end
        end
    end

    table.sort(all_tools)
    return all_tools
end

-- Parse YAML-like content from Mason registry package files
local function parse_mason_package(file_path)
    local content = read_file(file_path)
    if not content then
        return nil
    end

    local package_info = {}

    -- Extract name
    local name = content:match("name:%s*([^\r\n]+)")
    if name then
        package_info.name = name:gsub("^%s+", ""):gsub("%s+$", "")
    end

    -- Extract source.id to determine package type
    local source_id = content:match("source:%s*\r?\n%s*id:%s*([^\r\n]+)")
    if source_id then
        package_info.source_id = source_id:gsub("^%s+", ""):gsub("%s+$", "")

        -- Extract package type from source.id
        local pkg_type = source_id:match("^pkg:([^/]+)")
        if pkg_type then
            package_info.package_type = pkg_type
        end
    end

    return package_info
end

-- Map package types to runtime requirements
local function get_runtime_for_package_type(package_type)
    local type_to_runtime = {
        npm = {"nodejs", "npm"},
        cargo = {"cargo", "rustc"},
        gem = {"ruby", "gem"},
        pip = {"python3", "pip"},
        pypi = {"python3", "pip"},
        go = {"go"},
        golang = {"go"},
        composer = {"php", "composer"},
        nuget = {"dotnet-sdk"},
        opam = {"ocaml", "opam"},
        luarocks = {"lua", "luarocks"}
    }

    return type_to_runtime[package_type] or {}
end

-- Extract runtime dependencies for tools using Mason registry
local function get_runtime_dependencies(mason_path, tools)
    local runtime_deps = {}

    for _, tool in ipairs(tools) do
        local package_path = mason_path .. "/packages/" .. tool .. "/package.yaml"
        local package_info = parse_mason_package(package_path)

        if package_info and package_info.package_type then
            local runtimes = get_runtime_for_package_type(package_info.package_type)
            if #runtimes > 0 then
                runtime_deps[tool] = runtimes
            end
        end
    end

    return runtime_deps
end

-- Verify if a nixpkgs package exists
local function verify_nixpkg_exists(nixpkg_path)
    -- Use nix-instantiate to check if package exists
    local cmd = string.format("nix-instantiate --eval --expr 'with import <nixpkgs> {}; %s.name or \"%s\"' 2>/dev/null", nixpkg_path, nixpkg_path)
    local handle = io.popen(cmd)
    if not handle then
        return false
    end

    local result = handle:read("*line")
    local exit_code = handle:close()

    -- If command succeeded and returned something (not just the path), package exists
    return exit_code and result and result ~= '""' and result ~= ("\"" .. nixpkg_path .. "\"")
end

-- Nixpkgs package resolution strategies with verification
local function resolve_package_name(dep_name)
    -- Strategy 1: Package managers should not be mapped (they're not standalone packages)
    local package_managers = {"pip", "npm", "composer", "luarocks", "opam", "gem"}
    for _, pm in ipairs(package_managers) do
        if dep_name == pm then
            return nil  -- Don't map package managers
        end
    end

    -- Strategy 2: Direct exact matches (known package name differences)
    local direct_mappings = {
        -- Core LazyVim tools
        rg = "ripgrep",
        fdfind = "fd",
        fd = "fd",
        git = "git",
        fzf = "fzf",
        curl = "curl",
        lazygit = "lazygit",

        -- Language servers and tools
        delta = "delta",
        rust_analyzer = "rust-analyzer",
        ["rust-analyzer"] = "rust-analyzer",
        bacon = "bacon",
        shellcheck = "shellcheck",
        hadolint = "hadolint",
        gitui = "gitui",
        taplo = "taplo",
        stylua = "stylua",
        clangd = "clang-tools",
        helm = "kubernetes-helm",
        terraform = "terraform",
        gleam = "gleam",
        tinymist = "tinymist",
        ["haskell-language-server"] = "haskell-language-server",
        hls = "haskell-language-server",
        hlint = "hlint",
        jsonls = "vscode-langservers-extracted",
        ["elm-format"] = "elmPackages.elm-format",
        ["elm-language-server"] = "elmPackages.elm-language-server",

        -- Go tools with direct names
        gopls = "gopls",
        gofumpt = "gofumpt",
        goimports = "go",  -- goimports is part of the go package
        gomodifytags = "gomodifytags",
        impl = "impl",
        ["golangci-lint"] = "golangci-lint",
        delve = "delve",
        regols = "regols",

        -- Python tools
        black = "python3Packages.black",
        ruff = "python3Packages.ruff",
        sqlfluff = "sqlfluff",  -- Top-level package

        -- Node packages (top-level in nixpkgs)
        prettier = "prettier",
        eslint = "eslint",
        biome = "biome",
        oxlint = "oxlint",
        oxfmt = "oxfmt",
        tsgo = "typescript",  -- typescript-go was renamed to typescript (7.x)
        tsc = "typescript",
        tsgolint = "tsgolint",
        vtsls = "vtsls",

        -- LSP servers, keyed by their nvim-lspconfig name
        angularls = "angular-language-server",
        ansiblels = "ansible-language-server",
        bashls = "bash-language-server",
        dartls = "dart",
        docker_compose_language_service = "docker-compose-language-service",
        dockerls = "dockerfile-language-server",
        elixirls = "elixir-ls",
        elmls = "elmPackages.elm-language-server",
        helm_ls = "helm-ls",
        jdtls = "jdt-language-server",
        kotlin_language_server = "kotlin-language-server",
        marksman = "marksman",
        neocmake = "neocmakelsp",
        nil_ls = "nil",
        ocamllsp = "ocamlPackages.ocaml-lsp",
        omnisharp = "omnisharp-roslyn",
        prismals = "prisma-language-server",
        regal = "regal",
        ruby_lsp = "ruby-lsp",
        rubocop = "rubocop",
        terraformls = "terraform-ls",
        texlab = "texlab",
        thriftls = "thrift-ls",
        vue_ls = "vue-language-server",
        yamlls = "yaml-language-server",
        zls = "zls",

        -- Formatters (conform.nvim) and linters (nvim-lint), keyed by their
        -- conform/nvim-lint name
        cabal_fmt = "haskellPackages.cabal-fmt",
        dart_format = "dart",
        elm_format = "elmPackages.elm-format",
        erb_format = "rubyPackages.erb-formatter",
        forge_fmt = "foundry",
        fourmolu = "fourmolu",
        golangcilint = "golangci-lint",
        nixfmt = "nixfmt",
        php_cs_fixer = "phpPackages.php-cs-fixer",
        ["php-cs-fixer"] = "phpPackages.php-cs-fixer",
        phpcs = "phpPackages.php-codesniffer",
        statix = "statix",
        typstyle = "typstyle",

        -- Debug adapters
        codelldb = "vscode-extensions.vadimcn.vscode-lldb",
        ["js-debug-adapter"] = "vscode-js-debug",

        -- .NET tools
        fsautocomplete = "fsautocomplete",
        csharpier = "csharpier",
        netcoredbg = "netcoredbg",
        fantomas = "fantomas",

        -- CSS tools
        tailwindcss = "tailwindcss",

        -- Runtime packages
        nodejs = "nodejs",
        cargo = "cargo",
        rustc = "rustc",
        ruby = "ruby",
        python3 = "python3",
        go = "go",
        php = "php",
        ["dotnet-sdk"] = "dotnet-sdk",
        lua = "lua",
        ocaml = "ocaml"
    }

    if direct_mappings[dep_name] then
        return direct_mappings[dep_name]
    end

    -- Strategy 3: Top-level tools that exist directly
    local toplevel_tools = {
        ["ansible-lint"] = "ansible-lint",  -- Top-level package
        ["tflint"] = "tflint",
        ["ktlint"] = "ktlint",
        ["markdown-toc"] = "markdown-toc"
    }
    for tool, nixpkg_name in pairs(toplevel_tools) do
        if dep_name == tool then
            return nixpkg_name
        end
    end

    -- Strategy 4: Python packages (specific patterns that actually exist)
    local python_tools = {
        ["cmakelang"] = "cmakelang",       -- CMake formatting tools
        ["cmakelint"] = "cmakelint"        -- CMake linting
    }
    for tool, nixpkg_name in pairs(python_tools) do
        if dep_name == tool then
            return "python3Packages." .. nixpkg_name
        end
    end

    -- Strategy 5: Node tools (top-level in nixpkgs)
    local node_tools = {
        ["markdownlint-cli2"] = "markdownlint-cli2"
    }
    for tool, nixpkg_name in pairs(node_tools) do
        if dep_name == tool then
            return nixpkg_name
        end
    end

    -- Strategy 6: Ruby gems (be conservative)
    local ruby_tools = {
        ["erb-formatter"] = "erb-formatter"
    }
    for tool, nixpkg_name in pairs(ruby_tools) do
        if dep_name == tool then
            return "rubyPackages." .. nixpkg_name
        end
    end

    -- Strategy 7: Common transformations
    if dep_name:match("^node") then return "nodejs" end
    if dep_name == "python" then return "python3" end

    return nil  -- Could not resolve
end

-- Resolve and verify a package name, returning verified mapping or nil
local function resolve_and_verify_package(dep_name, verification_report)
    local suggested_nixpkg = resolve_package_name(dep_name)

    if not suggested_nixpkg then
        if verification_report then
            table.insert(verification_report.no_mapping, dep_name)
        end
        return nil
    end

    if not verify_enabled then
        return suggested_nixpkg
    end

    -- Verify the suggested mapping exists in nixpkgs
    if verify_nixpkg_exists(suggested_nixpkg) then
        table.insert(verification_report.verified, {tool = dep_name, nixpkg = suggested_nixpkg})
        print(string.format("  ✓ %s → %s", dep_name, suggested_nixpkg))
        return suggested_nixpkg
    else
        table.insert(verification_report.failed_verification, {tool = dep_name, suggested = suggested_nixpkg})
        print(string.format("  ✗ %s → %s (not verified, keeping mapping)", dep_name, suggested_nixpkg))
        return suggested_nixpkg
    end
end

-- Main extraction function
local function extract_dependencies(lazyvim_path, mason_path, output_file, extras_entries, cache_ops)
    print("=== LazyVim Dependencies Extraction ===")
    print("LazyVim path: " .. lazyvim_path)
    print("Mason path: " .. (mason_path or "not provided"))
    print("Output file: " .. output_file)

    -- Extract core dependencies from health.lua
    print("\n=== Extracting core dependencies ===")
    local core_deps = extract_core_dependencies(lazyvim_path)

    -- Extract extra dependencies
    print("\n=== Extracting extra dependencies ===")
    local extra_deps = extract_extra_dependencies(lazyvim_path, extras_entries, cache_ops)

    -- Get all unique tools
    local all_tools = get_all_tools(core_deps, extra_deps)
    print(string.format("\nTotal unique tools found: %d", #all_tools))

    -- Get runtime dependencies if Mason path provided
    local runtime_deps = {}
    if mason_path then
        print("\n=== Extracting runtime dependencies from Mason ===")
        runtime_deps = get_runtime_dependencies(mason_path, all_tools)
        local runtime_count = 0
        for _ in pairs(runtime_deps) do runtime_count = runtime_count + 1 end
        print(string.format("Found runtime dependencies for %d tools", runtime_count))
    end

    -- Build dependencies structure with verified nixpkgs mappings
    if verify_enabled then
        print("\n=== Building dependencies structure with nixpkgs verification ===")
    else
        print("\n=== Building dependencies structure (verification skipped) ===")
    end

    local verification_report = nil
    if verify_enabled then
        verification_report = {
            verified = {},
            failed_verification = {},
            no_mapping = {}
        }
    end

    local dependencies = {
        _comment = "LazyVim system dependencies with verified nixpkgs mappings - tools and their runtime_dependencies",
        generated = os.date("%Y-%m-%d %H:%M:%S"),
        lazyvim_path = lazyvim_path,
        mason_path = mason_path,

        core = {},
        extras = {},
    }

    -- Build core dependencies array with verified nixpkg mappings
    print("\nVerifying core dependencies:")
    for _, tool in ipairs(core_deps) do
        local nixpkg = resolve_and_verify_package(tool, verification_report)
        local entry = {name = tool}
        if nixpkg then
            entry.nixpkg = nixpkg
        end
        table.insert(dependencies.core, entry)
    end

    -- Process extras with verified mappings
    print("\nVerifying extra dependencies:")
    for extra_name, tools in pairs(extra_deps) do
        local extra_tools = {}

        for _, tool in ipairs(tools) do
            local nixpkg = resolve_and_verify_package(tool, verification_report)
            local entry = {name = tool}

            if nixpkg then
                entry.nixpkg = nixpkg
            end

            -- Add dependencies if they exist (verify each dependency)
            if runtime_deps[tool] then
                local deps = {}
                for _, dep_name in ipairs(runtime_deps[tool]) do
                    local dep_nixpkg = resolve_and_verify_package(dep_name, verification_report)
                    local dep_entry = {name = dep_name}
                    if dep_nixpkg then
                        dep_entry.nixpkg = dep_nixpkg
                    end
                    table.insert(deps, dep_entry)
                end
                if #deps > 0 then
                    entry.runtime_dependencies = deps
                end
            end

            table.insert(extra_tools, entry)
        end

        dependencies.extras[extra_name] = extra_tools
    end

    -- Write output file
    local function to_json(data, indent)
        -- Simple JSON serializer (reused from previous scripts)
        indent = indent or 0
        local spaces = string.rep("  ", indent)

        if type(data) == "table" then
            local is_array = true
            local max_index = 0
            for k, _ in pairs(data) do
                if type(k) ~= "number" then
                    is_array = false
                    break
                end
                max_index = math.max(max_index, k)
            end

            if is_array and max_index == #data and #data > 0 then
                local result = "[\n"
                for i, v in ipairs(data) do
                    result = result .. spaces .. "  " .. to_json(v, indent + 1)
                    if i < #data then result = result .. "," end
                    result = result .. "\n"
                end
                return result .. spaces .. "]"
            else
                local result = "{\n"
                local first = true
                local keys = {}
                for k in pairs(data) do table.insert(keys, k) end
                table.sort(keys)

                for _, k in ipairs(keys) do
                    local v = data[k]
                    if not first then result = result .. ",\n" end
                    first = false
                    result = result .. spaces .. '  "' .. k .. '": ' .. to_json(v, indent + 1)
                end

                if not first then result = result .. "\n" end
                return result .. spaces .. "}"
            end
        elseif type(data) == "string" then
            return '"' .. data:gsub('"', '\\"') .. '"'
        elseif type(data) == "boolean" then
            return tostring(data)
        elseif type(data) == "number" then
            return tostring(data)
        else
            return "null"
        end
    end

    local file = io.open(output_file, "w")
    if not file then
        error("Failed to open output file: " .. output_file)
    end

    file:write(to_json(dependencies))
    file:close()

    -- Deduplicate verification report entries
    if verification_report then
        local function deduplicate_list(list, key_field)
            local seen = {}
            local deduped = {}
            for _, item in ipairs(list) do
                local key = item[key_field]
                if not seen[key] then
                    seen[key] = true
                    table.insert(deduped, item)
                end
            end
            return deduped
        end

        local function deduplicate_strings(list)
            local seen = {}
            local deduped = {}
            for _, item in ipairs(list) do
                if not seen[item] then
                    seen[item] = true
                    table.insert(deduped, item)
                end
            end
            return deduped
        end

        local verified_deduped = deduplicate_list(verification_report.verified, "tool")
        local failed_deduped = deduplicate_list(verification_report.failed_verification, "tool")
        local no_mapping_deduped = deduplicate_strings(verification_report.no_mapping)

        local report_file = output_file:gsub("%.json$", "-verification-report.json")
        local report = {
            _comment = "Nixpkgs package verification report for LazyVim dependencies",
            generated = os.date("%Y-%m-%d %H:%M:%S"),
            summary = {
                total_tools = #all_tools,
                verified_mappings = #verified_deduped,
                failed_verifications = #failed_deduped,
                no_mapping_strategy = #no_mapping_deduped,
                success_rate = string.format("%.1f%%", (#verified_deduped / #all_tools) * 100)
            },
            verified = verified_deduped,
            failed_verification = failed_deduped,
            no_mapping = no_mapping_deduped
        }

        local report_file_handle = io.open(report_file, "w")
        if report_file_handle then
            report_file_handle:write(to_json(report))
            report_file_handle:close()
        end

        print("\n=== Verification Summary ===")
        print(string.format("Total tools analyzed: %d", #all_tools))
        print(string.format("✓ Verified mappings: %d", #verified_deduped))
        print(string.format("✗ Failed verifications: %d", #failed_deduped))
        print(string.format("? No mapping strategy: %d", #no_mapping_deduped))
        print(string.format("Success rate: %.1f%%", (#verified_deduped / #all_tools) * 100))
        print(string.format("Dependencies written to: %s", output_file))
        print(string.format("Verification report: %s", report_file))
    else
        print("Dependencies written to: " .. output_file)
    end
end

-- Command line interface
local function main()
    local lazyvim_path = arg[1]
    local mason_path = arg[2]  -- Optional
    local output_file = arg[3] or "data/dependencies.json"

    if not lazyvim_path then
        print("Usage: " .. arg[0] .. " <lazyvim_path> [mason_path] [output_file]")
        print("Example: " .. arg[0] .. " /tmp/lazyvim-temp /tmp/mason-registry data/dependencies.json")
        os.exit(1)
    end

    -- Verify LazyVim path exists
    local health_check = io.open(lazyvim_path .. "/lua/lazyvim/health.lua", "r")
    if not health_check then
        error("Invalid LazyVim path: " .. lazyvim_path .. " (health.lua not found)")
    end
    health_check:close()

    -- Verify Mason path if provided
    if mason_path then
        local mason_check = io.open(mason_path .. "/packages", "r")
        if not mason_check then
            print("Warning: Invalid Mason registry path: " .. mason_path .. " (packages directory not found)")
            mason_path = nil
        else
            io.close(mason_check)
        end
    end

    extract_dependencies(lazyvim_path, mason_path, output_file)
end

-- Run if called directly
if arg and arg[0] and arg[0]:match("extract%-dependencies") then
    main()
end

-- Export for testing
return {
    extract_dependencies = extract_dependencies,
    extract_core_dependencies = extract_core_dependencies,
    extract_extra_dependencies = extract_extra_dependencies,
    should_exclude_tool = should_exclude_tool,
    resolve_package_name = resolve_package_name
}
