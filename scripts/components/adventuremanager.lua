-- Both autumn presets share the last night segment and the same clock hand.
local PLENTY = { day = 12, dusk = 3, night = 1 }
local PARTS = { day = 5, dusk = 10, night = 1 }
local LONG_DAY = { day = 1.6, dusk = .7, night = .7 }
-- Autumn rain peaks at .66. Reserve strikes for the strongest storms.
local STRIKE_RATE = .60

local function PhaseAt(segs, time)
    local segment = time * 16
    if segment < segs.day then
        return "day"
    elseif segment < segs.day + segs.dusk then
        return "dusk"
    end
    return "night"
end

local function IndexIslands(world)
    local islands = {}
    for index, node in pairs(world.topology.nodes) do
        local id = world.topology.ids[index] or ""
        local tags = node.tags or {}
        if table.contains(tags, "parts_island") or id:find("The other side:", 1, true) then
            islands[index] = true
        elseif table.contains(tags, "start_island") or id:find("Land of Plenty:", 1, true) then
            islands[index] = false
            -- Upgrade maps generated before the dry island had the native rain exclusion.
            if not table.contains(tags, "norain") then
                node.tags = tags
                table.insert(tags, "norain")
            end
        end
    end
    return islands
end

local function UpdatePlayerIsland(player, area)
    local manager = TheWorld.components.adventuremanager
    if manager then
        manager:UpdatePlayer(player, area)
    end
end

local function WatchPlayer(world, player)
    player:ListenForEvent("changearea", UpdatePlayerIsland)
    player:DoTaskInTime(0, UpdatePlayerIsland)
end

local function StopWatchingPlayer(world, player)
    player:RemoveEventCallback("changearea", UpdatePlayerIsland)
    if player.components.rainimmunity then
        player.components.rainimmunity:RemoveSource(world)
    end
end

local function OnClockTick(world, data)
    local self = world.components.adventuremanager
    if not self then
        return
    end
    if world.ismastersim then
        local phase = PhaseAt(PARTS, data.time)
        if self.partsphase ~= phase then
            self.partsphase = phase
            if phase == "dusk" then
                world:PushEvent("ad_partsdusk")
            end
        end
    end
    if self.presentation then
        self.presentation:Update(data.time)
    end
end

-- Native thunder prefabs play on every client, including players on the dry island.
local function Thunder(world, self)
    self.thunder = nil
    if not world.state.israining then
        return
    end
    local rate = world.state.precipitationrate
    local delay = 30 + 10 * rate
    self.thunder = world:DoTaskInTime(GetRandomMinMax(delay, delay * 2), Thunder, self)
    local players = {}
    for _, player in ipairs(AllPlayers) do
        if self:IsOnPartsIsland(player) and player.userid and not player:HasTag("playerghost") then
            table.insert(players, player)
        end
    end
    if #players == 0 then
        return
    end
    if rate > STRIKE_RATE then
        local player = GetRandomItem(players)
        local angle = math.random() * TWOPI
        local radius = GetRandomMinMax(2, 10)
        local pos = player:GetPosition() + Vector3(math.cos(angle) * radius, 0, math.sin(angle) * radius)
        if self:IsPartsAtPoint(pos:Get()) then
            world:PushEvent("ms_sendlightningstrike", pos)
            return
        end
    end
    for _, player in ipairs(players) do
        SendModRPCToClient(GetClientModRPC("AdventureMode", "IslandThunder"), player.userid, rate > .5)
    end
end

local function OnRain(self, raining)
    if self.thunder then
        self.thunder:Cancel()
        self.thunder = nil
    end
    if raining then
        self.thunder = self.inst:DoTaskInTime(GetRandomMinMax(5, 15), Thunder, self)
    end
end

local AdventureManager = Class(function(self, inst)
    self.inst = inst
    self.islands = IndexIslands(inst)

    if inst.ismastersim then
        -- Restore the base clock even in saves that previously switched the whole world.
        inst:PushEvent("ms_setseasonsegmodifier", LONG_DAY)
        inst:PushEvent("ms_setprecipitationmode", "dynamic")
        inst:PushEvent("ms_setmoisturescale", 2)
        inst:PushEvent("ms_setlightningmode", "never")
        if inst.components.farming_manager then
            self.restoreSoil = require("adventureislandsoil")(self, inst.components.farming_manager)
        end
        if inst.components.regrowthmanager then
            self.restoreRegrowth = require("adventureislandregrowth")(self, inst.components.regrowthmanager)
        end
        self:WatchWorldState("israining", OnRain)
        OnRain(self, inst.state.israining)
        inst:ListenForEvent("ms_playerjoined", WatchPlayer)
        inst:ListenForEvent("ms_playerleft", StopWatchingPlayer)
        for _, player in ipairs(AllPlayers) do
            WatchPlayer(inst, player)
        end
    end

    if not TheNet:IsDedicated() then
        self.presentation = require("adventureislandpresentation")(self)
    end
    inst:ListenForEvent("clocktick", OnClockTick)
end)

function AdventureManager:IsPartsAtPoint(x, y, z)
    return self.islands[self.inst.Map:GetNodeIdAtPoint(x, y, z)]
end

function AdventureManager:IsOnPartsIsland(player)
    return player ~= nil and player._ad_parts_island ~= nil and player._ad_parts_island:value()
end

function AdventureManager:IsEntityOnPartsIsland(inst)
    if inst._ad_parts_island then
        return self:IsOnPartsIsland(inst)
    end
    local item = inst.components.inventoryitem
    local owner = item and item:GetGrandOwner() or inst.entity:GetParent()
    local root = owner or inst
    if root._ad_parts_island then
        return self:IsOnPartsIsland(root)
    end
    return self:IsPartsAtPoint(root.Transform:GetWorldPosition())
end

function AdventureManager:IsEarlyDusk(inst)
    return self.inst.state.isday and self:GetPartsPhase() == "dusk"
        and self:IsEntityOnPartsIsland(inst) == true
end

function AdventureManager:GetEntityPhase(inst)
    return self:IsEarlyDusk(inst) and "dusk" or self.inst.state.phase
end

function AdventureManager:GetPartsPhase()
    return PhaseAt(PARTS, self.inst.state.time)
end

function AdventureManager:GetClock(player, time)
    local segs = self:IsOnPartsIsland(player) and PARTS or PLENTY
    return segs, PhaseAt(segs, time or self.inst.state.time)
end

function AdventureManager:UpdatePlayer(player, area)
    local parts = self:IsPartsAtPoint(player.Transform:GetWorldPosition())
    if parts == nil and area and area.tags then
        if table.contains(area.tags, "parts_island") then
            parts = true
        elseif table.contains(area.tags, "start_island") then
            parts = false
        end
    end
    if parts == nil then
        -- A wormhole can briefly move the player outside any topology node.
        return
    end
    local changed = self:IsOnPartsIsland(player) ~= parts
    player._ad_parts_island:set(parts)
    local immunity = player.components.rainimmunity
    if parts then
        if immunity then
            immunity:RemoveSource(self.inst)
        end
        if changed then
            self.inst:PushEvent("enter_parts_island", { player = player, area = "parts_island" })
        end
    else
        if not immunity then
            player:AddComponent("rainimmunity")
        end
        player.components.rainimmunity:AddSource(self.inst)
    end
    if changed then
        player:PushEvent("ad_islandchanged", parts)
    end
end

function AdventureManager:OnRemoveFromEntity()
    local world = self.inst
    world:RemoveEventCallback("clocktick", OnClockTick)
    if world.ismastersim then
        if self.restoreSoil then
            self.restoreSoil()
        end
        if self.restoreRegrowth then
            self.restoreRegrowth()
        end
        self:StopWatchingWorldState("israining", OnRain)
        OnRain(self, false)
        world:PushEvent("ms_setlightningmode", "rain")
        world:RemoveEventCallback("ms_playerjoined", WatchPlayer)
        world:RemoveEventCallback("ms_playerleft", StopWatchingPlayer)
        for _, player in ipairs(AllPlayers) do
            StopWatchingPlayer(world, player)
        end
    end
    if self.presentation then
        self.presentation:OnRemove()
    end
end

function AdventureManager:GetDebugString()
    return string.format("Plenty: %s (dry), Parts: %s (%s)", PhaseAt(PLENTY, self.inst.state.time),
        self:GetPartsPhase(), self.inst.state.precipitation)
end

return AdventureManager
