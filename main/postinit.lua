local modimport = modimport
GLOBAL.setfenv(1, GLOBAL)

local prefab_posts = {
    "diviningrod",
    "forest",
    "player",
    "cave_entrance",
    "world",
    "world_network",
    "homesign",
    "statuemaxwell",
    "statueharp",
}

local components_posts = {
    "colourcube",
    "worldstate",
    "weather",
    "hallucinations",
    "frograin",
    "worldreset",
    "skinner",
}

local stategraphs_posts = {
    "SGbird",
    "SGwilson",
}

modimport("postinit/widgets/redux/templates")
modimport("postinit/widgets/playerdeathnotification")
modimport("postinit/twolands")
modimport("postinit/twolands_creatures")
modimport("postinit/twolands_items")

modimport("postinit/shardadventureindex")
modimport("postinit/shardindex")

modimport("postinit/entityscript")
modimport("postinit/frontend")
modimport("postinit/sim")
modimport("postinit/scenarios/camera_maxwellthrone")

for _, file_name in ipairs(prefab_posts) do
    modimport("postinit/prefabs/" .. file_name)
end

for _, file_name in ipairs(components_posts) do
    modimport("postinit/components/" .. file_name)
end

for _, file_name in ipairs(stategraphs_posts) do
    modimport("postinit/stategraphs/" .. file_name)
end
