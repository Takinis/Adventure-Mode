local AddComponentPostInit = AddComponentPostInit
local AddPrefabPostInit = AddPrefabPostInit
local AddStategraphPostInit = AddStategraphPostInit
GLOBAL.setfenv(1, GLOBAL)

local Islands = require("adventureislandentities")

-- Use the same source-based protection as rain domes so other sources survive
-- an island crossing. Portable objects need their position after placement.
local function WatchRain(inst)
    if not Islands.Active() or inst._ad_watch_rain then
        return
    end
    inst._ad_watch_rain = true
    inst:DoTaskInTime(0, Islands.UpdateShelter)
    inst:ListenForEvent("ondropped", Islands.UpdateShelter)
    inst:ListenForEvent("onputininventory", Islands.UpdateShelter)
    inst:ListenForEvent("onbuilt", Islands.UpdateShelter)
end

for _, name in ipairs({
    "campfire", "firepit", "coldfire", "coldfirepit", "portablefirepit", "pigtorch",
    "cotl_tabernacle_level1", "cotl_tabernacle_level2", "cotl_tabernacle_level3",
    "spoiled_food", "catcoonden", "floatinglantern", "yotr_decor_1", "yotr_decor_2",
}) do
    AddPrefabPostInit(name, WatchRain)
end

for _, name in ipairs({ "dryer", "dryingrack", "crop" }) do
    AddComponentPostInit(name, function(_, inst) WatchRain(inst) end)
end

-- These can travel through wormholes without being held by a player.
local function WatchMovingShelter(inst)
    if Islands.Active() then
        WatchRain(inst)
        inst:DoPeriodicTask(1, Islands.UpdateShelter)
    end
end
AddPrefabPostInit("catcoon", WatchMovingShelter)
AddPrefabPostInit("grassgekko", WatchMovingShelter)
AddComponentPostInit("wobyrack", function(_, inst) WatchMovingShelter(inst) end)

-- A newly wilted plant normally cancels its recovery delay at the next rain.
-- Dry plots must retain both the delay and the temperature check.
AddComponentPostInit("witherable", function(self, inst)
    if not Islands.Active() then
        return
    end
    local start = self.Start
    local onRain = ToolUtil.GetUpvalue(start, "ScheduleDelayTask.OnStartRain")
    local function Start(component)
        if component.withered and not inst:IsAsleep() then
            Islands.UpdateShelter(inst)
        end
        start(component)
        if component.is_watching_rain and onRain and inst.components.rainimmunity
            and inst.components.rainimmunity.sources[TheWorld] then
            component:StopWatchingWorldState("startrain", onRain)
            component.is_watching_rain = nil
        end
    end
    self.Start = Start
    self.OnEntityWake = Start
end)

AddComponentPostInit("hatchable", function(self, inst)
    if Islands.Active() then
        function self:GetHeaterPref()
            return self.heater_prefs[Islands.Phase(inst)]
        end
        function self:GetChillerPref()
            return self.chiller_prefs[Islands.Phase(inst)]
        end
    end
end)

AddPrefabPostInit("scrap_monoclehat", function(inst)
    if Islands.Active() then
        inst.components.equippable:SetDappernessFn(function(item, owner)
            return item.dapperness_per_phase[Islands.Phase(owner or item)] or TUNING.DAPPERNESS_TINY
        end)
    end
end)

local function ConfigureMushroom(inst)
    if not Islands.Active() then
        return
    end
    Islands.WatchPhase(inst, "iscave"..inst.data.open_time, "prefabs/mushrooms.lua")
    local pickable = inst.components.pickable
    pickable.onregenfn = Islands.AtPhase(pickable.onregenfn)
    local check = ToolUtil.GetUpvalue(Prefabs[inst.prefab].fn, "mushcommonfn.checkregrow")
    if check then
        for task in pairs(inst.pendingtasks or {}) do
            if task.fn == check then
                task.fn = function(mushroom)
                    if TheWorld.Map:CanPointHaveRain(mushroom.Transform:GetWorldPosition()) then
                        check(mushroom)
                    end
                end
                break
            end
        end
    end
end

for _, colour in ipairs({ "red", "green", "blue" }) do
    AddPrefabPostInit(colour.."_mushroom", ConfigureMushroom)
end

AddPrefabPostInit("mandrake_active", function(inst)
    if not Islands.Active() then
        return
    end
    local picked = inst.onpicked
    local check = ToolUtil.GetUpvalue(picked, "CheckDay")
    if check then
        function inst:onpicked(...)
            picked(self, ...)
            for task in pairs(self.pendingtasks or {}) do
                if task.fn == check then
                    task.fn = Islands.AtPhase(check)
                    break
                end
            end
        end
    end
end)

AddPrefabPostInit("pumpkin_lantern", function(inst)
    if Islands.Active() then
        Islands.WatchPhase(inst, "isday", "prefabs/pumpkin_lantern.lua")
        local item = inst.components.inventoryitem
        item.ondropfn = Islands.AtPhase(item.ondropfn)
    end
end)

-- Both entry and the delayed commit validate the phase.
AddStategraphPostInit("wilson", function(sg)
    local bedroll = sg.states.bedroll
    bedroll.onenter = Islands.AtPhase(bedroll.onenter)
    bedroll.events.animqueueover.fn = Islands.AtPhase(bedroll.events.animqueueover.fn)
    local tent = sg.states.tent
    tent.onenter = Islands.AtPhase(tent.onenter)
    tent.ontimeout = Islands.AtPhase(tent.ontimeout)
end)

AddComponentPostInit("sleepingbaguser", function(self, inst)
    if not Islands.Active() then
        return
    end
    local DoSleep, DoWakeUp = self.DoSleep, self.DoWakeUp
    local test = ToolUtil.GetUpvalue(DoSleep, "WakeUpTest")
    if not test then
        return
    end
    local function OnPhase(player, phase)
        if phase ~= self._ad_sleep_phase then
            self._ad_sleep_phase = phase
            test(player, phase)
        end
    end
    local function OnDusk()
        if Islands.EarlyDusk(inst) then
            OnPhase(inst, "dusk")
        end
    end
    function self:DoSleep(bed)
        DoSleep(self, bed)
        self._ad_sleep_phase = Islands.Phase(inst)
        inst:StopWatchingWorldState("phase", test)
        inst:WatchWorldState("phase", OnPhase)
        inst:ListenForEvent("ad_partsdusk", OnDusk, TheWorld)
    end
    function self:DoWakeUp(...)
        inst:StopWatchingWorldState("phase", OnPhase)
        inst:RemoveEventCallback("ad_partsdusk", OnDusk, TheWorld)
        self._ad_sleep_phase = nil
        return DoWakeUp(self, ...)
    end
end)

-- Smouldering can begin on any burnable. Inspect the location only when a
-- wildfire actually starts, not when every tree is created.
AddComponentPostInit("burnable", function(self)
    if Islands.Active() then
        local start = self.StartWildfire
        function self:StartWildfire(...)
            local previous = self.smolder_task
            start(self, ...)
            local task = self.smolder_task
            if not task or task == previous then
                return
            end
            local update = task.fn
            task.fn = function(inst, component)
                return Islands.AtWeather(inst, update, inst, component)
            end
        end
    end
end)

local function WatchHandheldFuel(inst)
    if not Islands.Active() then
        return
    end
    local fueled = inst.components.fueled
    local set = fueled.SetUpdateFn
    function fueled:SetUpdateFn(fn)
        if not fn then
            return set(self, nil)
        end
        set(self, function(item)
            local manager = TheWorld.components.adventuremanager
            if manager and manager:IsEntityOnPartsIsland(item) == false then
                self.rate = item._fuelratemult or 1
            else
                fn(item)
            end
        end)
    end
    if fueled.updatefn then
        fueled:SetUpdateFn(fueled.updatefn)
        fueled.updatefn(inst)
    end
end
AddPrefabPostInit("torch", WatchHandheldFuel)
AddPrefabPostInit("lighter", WatchHandheldFuel)
AddPrefabPostInit("redlantern", WatchHandheldFuel)

-- Apply the native bonus before GetInsulation clamps negative insulation.
AddComponentPostInit("temperature", function(self, inst)
    if not Islands.Active() then
        return
    end
    local get = self.GetInsulation
    function self:GetInsulation()
        local early = Islands.EarlyDusk(inst) == true
        if early ~= (self._ad_insulated == true) then
            self._ad_insulated = early
            if early then
                self:SetInsulationModifier(SEASONS.SUMMER, TheWorld, TUNING.DUSK_INSULATION_BONUS, "twolands")
            else
                self:RemoveInsulationModifier(SEASONS.SUMMER, TheWorld, "twolands")
            end
        end
        return get(self)
    end
end)

local function BindFireSound(self, inst)
    if not Islands.Active() then
        return
    end
    local update = self.OnUpdate
    function self:OnUpdate(dt)
        if not self.usedayparamforsound then
            return update(self, dt)
        end
        -- The native update handles flicker and only writes the sound parameter
        -- when its cached day flag changes. Keep a separate local flag.
        self.isday = TheWorld.state.isday
        update(self, dt)
        local day = Islands.Phase(inst) == "day"
        if day ~= self._ad_day then
            self._ad_day = day
            inst.SoundEmitter:SetParameter("fire", "daytime", day and 1 or 2)
        end
    end
end
AddComponentPostInit("firefx", BindFireSound)
AddComponentPostInit("freezefx", BindFireSound)
