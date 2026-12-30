local AddStategraphPostInit = AddStategraphPostInit
GLOBAL.setfenv(1, GLOBAL)

local function AdjustLandingPoint(inst)
    if not TheWorld.is_adventure or not TheWorld.ismastersim then
        return
    end

    local x, y, z = inst.Transform:GetWorldPosition()
    if y <= 0 or not TheWorld.Map:IsImpassableTileAtPoint(x, 0, z) then
        return
    end

    -- Sample both sides of each axis to avoid landing on the adjoining edge at a corner.
    local point = Vector3(x, 0, z)
    local offset = FindWalkableOffset(point, PI / 12, 1.25, 12)
        or FindWalkableOffset(point, 0, 1.5, 8)
    if offset ~= nil then
        inst.Physics:Teleport(x + offset.x, y, z + offset.z)
    end
end

AddStategraphPostInit("bird", function(sg)
    -- The spawner sets the final position after glide.onenter, including bait and trap targets.
    table.insert(sg.states.glide.timeline, 1, TimeEvent(0, AdjustLandingPoint))
end)
