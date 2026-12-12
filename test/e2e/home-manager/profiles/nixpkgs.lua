-- Assertions for the nixpkgs profile (see check.lua)
return function(t)
  for group, want in pairs({ picker = "snacks", cmp = "blink.cmp", explorer = "snacks" }) do
    local d = LazyVim.config.get_default(group)
    t.eq("default " .. group, d and d.name, want)
  end
end
