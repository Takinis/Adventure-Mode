local function en_zh(en, zh, zht)
    return (locale == "zh" or locale == "zhr") and zh or locale == "zht" and zht or en
end

name = en_zh("Adventure Mode", "冒险模式", "冒險模式")

folder_name = folder_name or "workshop-"
if not folder_name:find("workshop-") then
    name = name .. " - Dev"
end

description = en_zh(
    "Recreates the Adventure Mode experience from Don't Starve.",
    "本模组带来尽可能还原《饥荒》冒险模式的体验。",
    "本模組帶來盡可能還原《飢荒》冒險模式的體驗。"
)
author = "Sydney & Ardent & Kiseru"
forumthread = ""

version = "1.0.13"
api_version = 10

dst_compatible = true

client_only_mod = false
all_clients_require_mod = true

icon_atlas = "modicon.xml"
icon = "modicon.tex"

priority = 9999
server_filter_tags = {"adventure","adventure mode"}

mod_dependencies =
{
    {
        ["ShardWorldIndex"] = false,
        workshop = "workshop-3866551568",
    },
}

configuration_options = {}
