local modimport = modimport

local modules = {
    "worldsettings_overrides",
    "strings",
    "constants",
    "assets",
    "tuning",
    "containers",
    "vote",
    "RPC",
    "recipes",
    "postinit"
}

for i = 1, #modules do
    modimport("main/" .. modules[i])
end

if not modname:match("^workshop%-") and GLOBAL.kleifileexists(MODROOT .. "main/commands.lua") then
    modimport("main/commands")
end
