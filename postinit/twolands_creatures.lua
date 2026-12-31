local AddBrainPostInit = AddBrainPostInit
local AddPrefabPostInit = AddPrefabPostInit
local AddComponentPostInit = AddComponentPostInit
local AddStategraphPostInit = AddStategraphPostInit
GLOBAL.setfenv(1, GLOBAL)

local Islands = require("adventureislandentities")

-- Only adjust the daylight predicates. Combat, followers, panic and winter
-- behaviour still run in the original tree.
local function AdjustTree(node, inst, conditions)
    local atDusk = conditions[node.name]
    if atDusk ~= nil and node.fn then
        local original = node.fn
        node.fn = function(...)
            if not inst._quaking and Islands.EarlyDusk(inst) then
                return atDusk
            end
            return original(...)
        end
    elseif type(node.maxdist) == "function" then
        local night = ToolUtil.GetUpvalue(node.maxdist, "WANDER_DIST_NIGHT")
        if night then
            local distance = node.maxdist
            node.maxdist = function(entity)
                return Islands.EarlyDusk(entity) and night or distance(entity)
            end
        end
    elseif type(node.startfn) == "function" and ToolUtil.GetUpvalue(node.startfn, "SIT_BOY_DIST") then
        node.startfn = Islands.AtPhase(node.startfn)
    end
    for _, child in ipairs(node.children or {}) do
        AdjustTree(child, inst, conditions)
    end
end

local function RegisterBrain(name, conditions)
    AddBrainPostInit(name, function(brain)
        if brain.bt and Islands.Active() then
            AdjustTree(brain.bt.root, brain.inst, conditions)
        end
    end)
end

RegisterBrain("pigbrain", { IsDay = false, IsNight = true, ["Cave nightness"] = true })
RegisterBrain("spiderbrain", { IsDay = false })
RegisterBrain("mermbrain", { ["Should Go Home"] = false })
RegisterBrain("molebrain", { ["Is Day"] = false })
RegisterBrain("frogbrain", { ShouldGoHome = true })
RegisterBrain("mosquitobrain", { ShouldGoHome = false })
RegisterBrain("bunnymanbrain", { IsDay = false })
RegisterBrain("beefalobrain", {})
RegisterBrain("lightninggoatbrain", {})
RegisterBrain("houndbrain", {})
RegisterBrain("batbrain", { IsDay = false })
for _, name in ipairs({ "beebrain", "rabbitbrain", "butterflybrain", "perdbrain", "tallbirdbrain" }) do
    RegisterBrain(name, { IsNight = true })
end

local function SpiderDusk(inst, day, original)
    if not day and Islands.EarlyDusk(inst) then
        local spawner = inst.components.childspawner
        if spawner and not (inst.components.freezable and inst.components.freezable:IsFrozen()) then
            spawner:StartSpawning()
        end
    else
        original(inst, day)
    end
end

local function RegisterHome(name, variable, source, override)
    AddPrefabPostInit(name, function(inst)
        if not Islands.Active() then
            return
        end
        Islands.WatchPhase(inst, variable, "prefabs/"..source..".lua", override)
        local spawner = inst.components.spawner
        if spawner and spawner.onoccupied then
            spawner.onoccupied = Islands.AtPhase(spawner.onoccupied)
        end
        local children = inst.components.childspawner
        if children and children.onspawned and source == "mermhouse" then
            children.onspawned = Islands.AtPhase(children.onspawned)
        end
    end)
end

RegisterHome("pond", "isday", "pond")
RegisterHome("pond_mos", "isday", "pond")
RegisterHome("beehive", "isday", "beehive")
RegisterHome("beebox", "iscaveday", "beebox")
AddPrefabPostInit("beebox", function(inst)
    if Islands.Active() then
        local enter = inst:GetAdventureEventCallback("enterlight", inst, "scripts/prefabs/beebox.lua")
        if enter then
            inst:RemoveEventCallback("enterlight", enter)
            inst:ListenForEvent("enterlight", Islands.AtPhase(enter))
        end
    end
end)
RegisterHome("rabbithole", "isday", "rabbithole")
RegisterHome("molehill", "iscaveday", "molehill")
RegisterHome("mermhouse", "isday", "mermhouse")
RegisterHome("mermhouse_crafted", "isday", "mermhouse")
AddPrefabPostInit("mermwatchtower", function(inst)
    if Islands.Active() and inst.components.childspawner and inst.components.childspawner.onspawned then
        local spawner = inst.components.childspawner
        spawner.onspawned = Islands.AtPhase(spawner.onspawned)
    end
end)
for _, name in ipairs({ "spiderden", "spiderden_2", "spiderden_3" }) do
    RegisterHome(name, "iscaveday", "spiderden", SpiderDusk)
end

local function AdjustSleep(inst)
    local sleeper = inst.components.sleeper
    if not sleeper then
        return
    end
    local sleep, wake = sleeper.sleeptestfn, sleeper.waketestfn
    if sleep and wake then
        sleeper.sleeptestfn = function(entity)
            return not Islands.EarlyDusk(entity) and sleep(entity)
        end
        sleeper.waketestfn = function(entity)
            return Islands.EarlyDusk(entity) or wake(entity)
        end
    end
end

for _, name in ipairs({ "spider", "spider_warrior", "merm", "mermguard", "mole", "bunnyman" }) do
    AddPrefabPostInit(name, function(inst)
        if Islands.Active() then
            AdjustSleep(inst)
            if inst:HasTag("spider") and inst.OnEntitySleep then
                inst.OnEntitySleep = Islands.AtPhase(inst.OnEntitySleep)
            end
        end
    end)
end

AddComponentPostInit("butterflyspawner", function(self)
    if not Islands.Active() then
        return
    end
    local spawn = ToolUtil.GetUpvalue(self.OnPostInit, "ToggleUpdate.ScheduleSpawn.SpawnButterflyForPlayer")
    if spawn then
        local find = ToolUtil.GetUpvalue(spawn, "GetSpawnPoint")
        if find then
            ToolUtil.SetUpvalue(spawn, "GetSpawnPoint", function(player)
                if not Islands.EarlyDusk(player) then
                    return find(player)
                end
            end)
        end
    end
end)

-- BirdSpawner multiplies delays for the entire forest. Cancel just its rain
-- factor on the dry island, keeping attraction bonuses and the population cap.
AddComponentPostInit("birdspawner", function(self)
    if not Islands.Active() or TUNING.BIRD_RAIN_FACTOR <= 0 then
        return
    end
    local schedule = ToolUtil.GetUpvalue(self.OnPostInit, "ToggleUpdate.ScheduleSpawn")
    local calc = schedule and ToolUtil.GetUpvalue(schedule, "CalcValue")
    if calc then
        ToolUtil.SetUpvalue(schedule, "CalcValue", function(player, base, modifier)
            local value = calc(player, base, modifier)
            local manager = TheWorld.components.adventuremanager
            if manager and TheWorld.state.israining and player and not manager:IsOnPartsIsland(player)
                and (modifier == "mindelay" or modifier == "maxdelay") then
                return value / TUNING.BIRD_RAIN_FACTOR
            end
            return value
        end)
    end
end)

local function RefreshAbigail(inst)
    local early = Islands.EarlyDusk(inst) == true
    if early ~= inst._ad_early then
        inst._ad_early = early
        inst:UpdateDamage()
    end
end

AddPrefabPostInit("abigail", function(inst)
    if Islands.Active() and inst.UpdateDamage then
        inst._ad_early = false
        inst.UpdateDamage = Islands.AtPhase(inst.UpdateDamage)
        inst:ListenForEvent("ad_partsdusk", function() RefreshAbigail(inst) end, TheWorld)
        -- A follower can change islands without its owner changing area.
        inst:DoPeriodicTask(1, RefreshAbigail, 0)
    end
end)

AddStategraphPostInit("abigail", function(sg)
    for _, name in ipairs({ "gestalt_loop_attack", "gestalt_loop_homing_attack" }) do
        local state = sg.states[name]
        if state then
            state.onenter = Islands.AtPhase(state.onenter)
        end
    end
end)

local DAYLIGHT = { "daylight" }
local EXCLUDE = { "INLIMBO" }

local function HasDaylight(inst)
    local x, y, z = inst.Transform:GetWorldPosition()
    for _, light in ipairs(TheSim:FindEntities(x, y, z, TUNING.DAYLIGHT_SEARCH_RANGE, DAYLIGHT, EXCLUDE)) do
        local radius = light.Light:GetCalculatedRadius() * .7
        if light:GetDistanceSqToPoint(x, y, z) < radius * radius then
            return true
        end
    end
    return false
end

AddPrefabPostInit("wormwood", function(inst)
    if not Islands.Active() or not inst.UpdatePhotosynthesisState then
        return
    end
    local update = inst.UpdatePhotosynthesisState
    function inst:UpdatePhotosynthesisState(day)
        if day and self.fullbloom and Islands.EarlyDusk(self) then
            day = HasDaylight(self)
        end
        update(self, day)
    end
    local function Refresh()
        inst:UpdatePhotosynthesisState(TheWorld.state.isday)
    end
    inst:ListenForEvent("ad_partsdusk", Refresh, TheWorld)
    inst:ListenForEvent("ad_islandchanged", Refresh)
end)

AddComponentPostInit("avengingghost", function(self, inst)
    if not Islands.Active() then
        return
    end
    local damage = ToolUtil.GetUpvalue(self.StartAvenging, "SetGhostDamage")
    if damage then
        local update = Islands.AtPhase(damage)
        local function Refresh()
            if inst.ghost_attack_fx then
                update(inst, true)
            end
        end
        local StartAvenging = self.StartAvenging
        function self:StartAvenging(time)
            StartAvenging(self, time)
            if Islands.EarlyDusk(inst) then
                Refresh()
            end
        end
        inst:ListenForEvent("ad_partsdusk", Refresh, TheWorld)
        inst:ListenForEvent("ad_islandchanged", Refresh)
    end
end)

AddComponentPostInit("hunter", function(self)
    if not Islands.Active() then
        return
    end
    local update, scope, slot = ToolUtil.GetUpvalue(self.LongUpdate, "OnCooldownEnd.BeginHunt.OnUpdateHunt")
    if update then
        debug.setupvalue(scope, slot, function(world, hunt)
            return Islands.AtWeather(hunt.lastdirt or hunt.activeplayer, update, world, hunt)
        end)
    end
end)

local function OnEarlyDusk(inst, variable, source)
    if Islands.EarlyDusk(inst) then
        local fn = TheWorld.components.worldstate:GetWorldStateWatchFn(variable, inst, inst, source)
        if fn then
            fn(inst)
        end
    end
end

local function WatchHomecoming(name, variable, source)
    AddPrefabPostInit(name, function(inst)
        if Islands.Active() then
            inst:ListenForEvent("ad_partsdusk", function()
                OnEarlyDusk(inst, variable, source)
            end, TheWorld)
            if inst.OnEntitySleep then
                inst.OnEntitySleep = Islands.AtPhase(inst.OnEntitySleep)
            end
            local sleeper = inst.components.sleeper
            if sleeper and sleeper.sleeptestfn then
                sleeper.sleeptestfn = Islands.AtPhase(sleeper.sleeptestfn)
            end
            if inst.inittask and (name == "rabbithouse" or name == "pighouse") then
                local init = inst.inittask.fn
                inst.inittask.fn = function(house)
                    init(house)
                    if house.inittask then
                        house.inittask.fn = Islands.AtPhase(house.inittask.fn)
                    end
                end
            end
        end
    end)
end

WatchHomecoming("rabbithouse", "stopcaveday", "prefabs/rabbithouse.lua")
WatchHomecoming("pighouse", "startcavedusk", "prefabs/pighouse.lua")
WatchHomecoming("hound", "stopday", "prefabs/hound.lua")
WatchHomecoming("warglet", "stopday", "prefabs/warglet.lua")

AddPrefabPostInit("pigguard", function(inst)
    if Islands.Active() then
        local combat = inst.components.combat
        if combat.targetfn and combat.keeptargetfn then
            combat.targetfn = Islands.AtPhase(combat.targetfn)
            combat.keeptargetfn = Islands.AtPhase(combat.keeptargetfn)
        end
    end
end)
