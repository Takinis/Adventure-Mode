local Spawn = {}

local function DistanceSq(point, other)
    return (point.x - other.x)^2 + (point.z - other.z)^2
end

function Spawn.RepairEnding(ents)
    local points = ents.spawnpoint_master
    local rods = ents.diviningrodstart
    -- Old MaxHomeStart layouts added a second, out-of-bounds master point.
    local best, distance
    local throne = ents.maxwellthrone and ents.maxwellthrone[1]
    local lock = ents.maxwelllock and ents.maxwelllock[1]
    local expected
    if throne and lock and not (rods and rods[1]) then
        local scale = TILE_SCALE / 64
        expected = {
            x = throne.x + (7630 - 2204) * (lock.x > throne.x and scale or -scale),
            z = throne.z - (lock.z > throne.z and scale or -scale),
        }
        rods = { expected }
    end
    for _, point in ipairs(points or {}) do
        for _, rod in ipairs(rods or {}) do
            local d = DistanceSq(point, rod)
            if not distance or d < distance then
                best, distance = point, d
            end
        end
    end
    if expected and (not distance or distance > 16) then
        ents.spawnpoint_master = { expected }
    elseif best then
        ents.spawnpoint_master = { best }
    end
end

local IGNORE = { "INLIMBO", "FX", "DECOR" }
local function Clear(point, reserved, player)
    local map = TheWorld.Map
    if not map:IsAboveGroundAtPoint(point:Get()) or map:IsGroundTargetBlocked(point, .7) then
        return false
    end
    for _, other in ipairs(reserved) do
        if DistanceSq(point, other) < 2.25 then
            return false
        end
    end
    for _, ent in ipairs(TheSim:FindEntities(point.x, 0, point.z, 5, nil, IGNORE)) do
        if ent ~= player then
            local radius = ent:GetPhysicsRadius(0)
            if ent:HasTag("player") or ent:HasTag("blocker") or ent:HasTag("structure") then
                radius = math.max(radius, .8)
            end
            if radius > 0 and ent:GetDistanceSqToPoint(point) < (radius + .7)^2 then
                return false
            end
        end
    end
    return true
end

local function FindSpot(center, reserved, player)
    if Clear(center, reserved, player) then
        return center
    end
    local function Test(point)
        return Clear(point, reserved, player)
    end
    for radius = 2, 12, 2 do
        local offset = FindWalkableOffset(center, #reserved * 2.399963, radius, 16, true, false, Test)
        if offset then
            return center + offset
        end
    end
    -- A blocker on the anchor can make every line-of-sight check fail.
    for radius = 2, 12, 2 do
        local offset = FindWalkableOffset(center, 0, radius, 24, false, false, Test)
        if offset then
            return center + offset
        end
    end
    -- A completely enclosed spawn can be crowded. Prefer sharing safe ground.
    if #reserved > 0 then
        return reserved[1]
    end
    return center
end

function Spawn.Prepare(world, run, ents)
    local point = ents and ents.spawnpoint_master and ents.spawnpoint_master[1]
    if not point or not run or run.secondary then
        return
    end
    local center = Vector3(point.x, point.y or 0, point.z)
    local pending = {}
    local reserved = {}
    if run.pending_player_session_id == world.meta.session_identifier then
        for _, session in ipairs(run.pending_player_sessions or {}) do
            local ok, record = RunInSandboxSafe(session.data or "")
            if ok and type(record) == "table" then
                local spot = FindSpot(center, reserved)
                table.insert(reserved, spot)
                record.x, record.y, record.z = spot:Get()
                session.data = DataDumper(record, nil, BRANCH ~= "dev")
                pending[session.userid] = true
            end
        end
    end

    -- Check again when the real player connects: a base or another player may
    -- already occupy the spot. Ordinary reconnects keep their saved position.
    local spawner = world.components.playerspawner
    local spawn = spawner.SpawnAtLocation
    function spawner:SpawnAtLocation(inst, player, x, y, z, loading)
        local arriving = pending[player.userid] or self:IsPlayersInitialSpawn(player)
        if arriving and run.current_preset == "ENDING" and not player.is_snapshot_user_session then
            player._ad_ending_arrival = true
        end
        if (not loading and arriving) or pending[player.userid] then
            pending[player.userid] = nil
            local target = Vector3(x, y, z)
            if not loading or DistanceSq(target, center) <= 144 then
                if not Clear(target, {}, player) then
                    x, y, z = FindSpot(center, {}, player):Get()
                end
            end
        end
        return spawn(self, inst, player, x, y, z, loading)
    end
end

return Spawn
