local Islands = {}

function Islands.Active()
    return TheWorld and TheWorld.ismastersim and TheWorld.is_adventure
        and (TheWorld.components.adventuremanager ~= nil or TheWorld:IsAdventurePreset("TWOLANDS"))
end

function Islands.EarlyDusk(inst)
    local manager = TheWorld and TheWorld.components.adventuremanager
    return manager and manager:IsEarlyDusk(inst)
end

function Islands.Phase(inst)
    return Islands.EarlyDusk(inst) and "dusk" or TheWorld.state.phase
end

-- Some synchronous vanilla callbacks test TheWorld.state internally. Only the
-- individual function sees this view, including during nested calls to other prefabs.
-- Never change TheWorld.state, which the host and every player share.
local DUSK = { phase = "dusk", cavephase = "dusk", isday = false, iscaveday = false, isdusk = true, iscavedusk = true }
local DRY = { israining = false, iswet = false, precipitation = "none", precipitationrate = 0, wetness = 0 }

local function WithState(fn, overrides, ...)
    local env = getfenv(fn)
    local state = setmetatable({}, { __index = function(_, key)
        if overrides[key] ~= nil then
            return overrides[key]
        end
        return TheWorld.state[key]
    end })
    local world = setmetatable({ state = state }, { __index = TheWorld })
    setfenv(fn, setmetatable({ TheWorld = world }, { __index = env }))
    local ok, result, second = pcall(fn, ...)
    setfenv(fn, env)
    if not ok then
        error(result, 0)
    end
    return result, second
end

function Islands.AtPhase(fn)
    return function(inst, ...)
        if Islands.EarlyDusk(inst) then
            return WithState(fn, DUSK, inst, ...)
        end
        return fn(inst, ...)
    end
end

function Islands.AtWeather(inst, fn, ...)
    local manager = TheWorld.components.adventuremanager
    if manager and inst and manager:IsEntityOnPartsIsland(inst) == false then
        return WithState(fn, DRY, ...)
    end
    return fn(...)
end

-- A fixed object's original watch must only fire once per local transition.
-- Use its native callback so that e.g. ponds recall their own children.
local function BindPhase(inst, variable, source, override)
    local world = TheWorld
    local fn = world.components.worldstate:GetWorldStateWatchFn(variable, inst, inst, source)
    if not fn then
        return
    end
    local dusk = variable == "iscavedusk" or variable == "isdusk"
    if variable == "phase" then
        dusk = "dusk"
    end
    local previous = world.state[variable]
    local function Notify(_, value)
        if value ~= previous then
            previous = value
            if override then
                override(inst, value, fn)
            else
                fn(inst, value)
            end
        end
    end
    local function Refresh()
        if Islands.EarlyDusk(inst) then
            Notify(inst, dusk)
        else
            Notify(inst, world.state[variable])
        end
    end
    inst:StopWatchingWorldState(variable, fn)
    inst:WatchWorldState(variable, Notify)
    inst:ListenForEvent("ad_partsdusk", Refresh, world)
    Refresh()
end

function Islands.WatchPhase(inst, variable, source, override)
    if Islands.Active() then
        -- Pond and hive prefabs install their own watchers on the first tick.
        inst:DoTaskInTime(FRAMES, BindPhase, variable, source, override)
    end
end

function Islands.UpdateShelter(inst)
    local manager = TheWorld.components.adventuremanager
    if not manager then
        return
    end
    local parts = manager:IsEntityOnPartsIsland(inst)
    local immunity = inst.components.rainimmunity
    if parts == false then
        if not immunity then
            inst:AddComponent("rainimmunity")
        end
        inst.components.rainimmunity:AddSource(TheWorld)
    elseif parts and immunity then
        immunity:RemoveSource(TheWorld)
    end
end

return Islands
