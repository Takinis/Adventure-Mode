local AddComponentPostInit = AddComponentPostInit
GLOBAL.setfenv(1, GLOBAL)

-- Keep the native local player's night, vision and despawn handling.
AddComponentPostInit("hallucinations", function(self, inst)
    if not inst.is_adventure then
        return
    end
    local hallucinations = ToolUtil.GetUpvalue(self.GetDebugString, "_hallucinations")
    local eyes = hallucinations and hallucinations.creepyeyes
    if not eyes then
        return
    end
    local spawn = eyes.params.spawnfn
    local track = ToolUtil.GetUpvalue(spawn, "StartTracking")
    local repeat_spawn = ToolUtil.GetUpvalue(spawn, "RepeatHallucination")
    if not track or not repeat_spawn then
        return
    end

    eyes.params.spawnfn = function(world, effect)
        if not world:IsAdventurePreset("ENDING") or not ThePlayer then
            return spawn(world, effect)
        end
        if effect.count >= 6 then
            return repeat_spawn(effect, 1)
        end
        local x, _, z = ThePlayer.Transform:GetWorldPosition()
        local angle = math.random() * TWOPI
        local radius = 5 + math.random() * 10
        x = x + radius * math.cos(angle)
        z = z - radius * math.sin(angle)
        if TheSim:GetLightAtPoint(x, 0, z) > .05 then
            return repeat_spawn(effect, .25)
        end
        local entity = SpawnPrefab(effect.name)
        entity.Transform:SetPosition(x, 0, z)
        track(effect, entity)
        repeat_spawn(effect)
    end
end)
