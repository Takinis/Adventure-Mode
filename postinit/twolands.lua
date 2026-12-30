local AddClassPostConstruct = AddClassPostConstruct
local AddComponentPostInit = AddComponentPostInit
local AddClientModRPCHandler = AddClientModRPCHandler
GLOBAL.setfenv(1, GLOBAL)

local Islands = require("adventureislandentities")

AddClassPostConstruct("widgets/uiclock", function(clock)
    if not TheWorld or not TheWorld.is_adventure then
        return
    end
    local OnClockTick = clock.OnClockTick
    function clock:OnClockTick(data)
        local manager = TheWorld.components.adventuremanager
        if manager then
            local segs, phase = manager:GetClock(ThePlayer, data.time)
            if self._daysegs ~= segs.day then
                self:OnClockSegsChanged(segs)
            end
            if self._phase ~= phase then
                self:OnPhaseChanged(phase)
            end
        end
        OnClockTick(self, data)
    end
end)

-- Replace just the daylight term during the extra dusk on the parts island.
-- The native recalculation still handles equipment, auras, wetness and multipliers.
AddComponentPostInit("sanity", function(self, inst)
    if not Islands.Active() then
        return
    end
    local Recalc = self.Recalc
    local drains = ToolUtil.GetUpvalue(Recalc, "LIGHT_SANITY_DRAINS")
    if not drains then
        return
    end
    function self:Recalc(dt)
        local manager = TheWorld.components.adventuremanager
        local delta = 0
        if manager and TheWorld.state.isday and manager:IsOnPartsIsland(inst)
            and not self.light_drain_immune_sources:Get() then
            local _, phase = manager:GetClock(inst)
            if phase == "dusk" then
                local rates = drains[self.mode]
                local light = CanEntitySeeInDark(inst) and .9 or inst.LightWatcher:GetLightValue()
                local rate = light > TUNING.SANITY_HIGH_LIGHT and rates.NIGHT_LIGHT
                    or light < TUNING.SANITY_LOW_LIGHT and rates.NIGHT_DARK or rates.NIGHT_DIM
                delta = rate * self.night_drain_mult - rates.DAY
            end
        end
        self.externalmodifiers:SetModifier(TheWorld, delta, "twolands_dusk")
        return Recalc(self, dt)
    end
end)

AddComponentPostInit("inventoryitemmoisture", function(self, inst)
    if not Islands.Active() then
        return
    end
    local GetTargetMoisture = self.GetTargetMoisture
    function self:GetTargetMoisture()
        local target = GetTargetMoisture(self)
        if target > 0 and not self.externallycontrolled and not inst.components.inventoryitem.owner
            and not (inst.components.floater and inst.components.floater:IsFloating())
            and not TheWorld.Map:CanPointHaveRain(inst.Transform:GetWorldPosition()) then
            return 0
        end
        return target
    end
end)

AddClientModRPCHandler("AdventureMode", "IslandThunder", function(close)
    local manager = TheWorld and TheWorld.components.adventuremanager
    if manager and manager:IsOnPartsIsland(ThePlayer) and TheFocalPoint then
        TheFocalPoint.SoundEmitter:PlaySound(close and "dontstarve/rain/thunder_close" or "dontstarve/rain/thunder_far")
        if close then
            TheWorld:PushEvent("screenflash", .5)
        end
    end
end)
