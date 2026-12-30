-- RegrowthManager advances one clock per queue and stops at the first unripe
-- timer. Resources with different local rates must not share a queue.
local function MushroomRate(manager, phase)
    return function()
        return manager:GetPartsPhase() == phase and TUNING.MUSHROOM_REGROWTH_TIME_FAST_MULT
            or TUNING.MUSHROOM_REGROWTH_TIME_MULT
    end
end

local function DryFlowerRate()
    -- Flowers require residual ground wetness after rain.
    return 0
end

local function Earlier(a, b)
    return a.regrowtime < b.regrowtime
end

local ISLAND_RESOURCES = {
    flower = true,
    red_mushroom = true,
    green_mushroom = true,
    blue_mushroom = true,
    carrot_planted = true,
    rabbithole = true,
    mandrake_planted = true,
    reeds = true,
}

return function(manager, regrowth)
    local append, appendScope, appendIndex = ToolUtil.GetUpvalue(regrowth.OnLoad, "AppendTimer")
    local lists = ToolUtil.GetUpvalue(regrowth.LongUpdate, "_lists")
    local times = ToolUtil.GetUpvalue(regrowth.LongUpdate, "_internaltimes")
    local types = ToolUtil.GetUpvalue(regrowth.LongUpdate, "_regrowthvalues")
    local grow, growScope, growIndex = ToolUtil.GetUpvalue(regrowth.LongUpdate, "DoRegrowth")
    local test, testScope, testIndex
    if grow then
        test, testScope, testIndex = ToolUtil.GetUpvalue(grow, "TestForRegrow")
    end
    if not (append and lists and times and types and test
        and types.red_mushroom and types.green_mushroom and types.flower) then
        print("[Adventure Mode] Regional regrowth unavailable")
        return
    end

    -- The native clock follows Plenty, while the native rain falls on Parts.
    local queues = {
        red_mushroom = { parts = true, rate = MushroomRate(manager, "day") },
        green_mushroom = { parts = true, rate = MushroomRate(manager, "dusk") },
        flower = { parts = false, rate = DryFlowerRate },
    }
    for prefab, queue in pairs(queues) do
        local config = types[prefab]
        queue.key = "twolands_"..prefab
        regrowth:SetRegrowthForType(queue.key, config.regrowtime, config.product, queue.rate)
    end

    local function AppendByIsland(key, timer)
        local queue = queues[key]
        if queue and manager:IsPartsAtPoint(timer.position:Get()) == queue.parts then
            timer.regrowtime = timer.regrowtime - times[key] + times[queue.key]
            key = queue.key
        end
        append(key, timer)
    end

    -- Both beginregrowth and OnLoad close over the same AppendTimer. The
    -- adventure snapshot can arrive after the original timers have loaded.
    debug.setupvalue(appendScope, appendIndex, AppendByIsland)
    for prefab in pairs(queues) do
        local list = lists[prefab]
        if list then
            lists[prefab] = nil
            local it = list:Iterator()
            local timer = it:Next()
            while timer do
                AppendByIsland(prefab, timer)
                timer = it:Next()
            end
        end
    end

    -- Keep native terrain, blocker, player distance and retry checks. The
    -- randomized candidate must also belong to the original island.
    local origin
    debug.setupvalue(testScope, testIndex, function(x, y, z, tile)
        return (origin == nil or manager:IsPartsAtPoint(x, y, z) == origin)
            and test(x, y, z, tile)
    end)
    debug.setupvalue(growScope, growIndex, function(key, product, position)
        local previous = origin
        origin = nil
        if ISLAND_RESOURCES[product] then
            origin = manager:IsPartsAtPoint(position:Get())
        end
        local status = grow(key, product, position)
        origin = previous
        return status
    end)

    -- OnSave already converts each deadline to remaining time. Store only
    -- vanilla prefab names so the same save can be read without this adapter.
    local save = regrowth.OnSave
    function regrowth:OnSave()
        local data = save(self)
        for prefab, queue in pairs(queues) do
            local extra = data.timers[queue.key]
            if extra then
                local group = data.timers[prefab] or {}
                for _, timer in ipairs(extra) do
                    table.insert(group, timer)
                end
                table.sort(group, Earlier)
                data.timers[prefab] = group
                data.timers[queue.key] = nil
            end
        end
        return data
    end

    return function()
        local data = regrowth:OnSave()
        regrowth.OnSave = save
        debug.setupvalue(appendScope, appendIndex, append)
        debug.setupvalue(growScope, growIndex, grow)
        debug.setupvalue(testScope, testIndex, test)
        local timers = {}
        for prefab, queue in pairs(queues) do
            timers[prefab] = data.timers[prefab]
            lists[prefab], lists[queue.key] = nil, nil
            types[queue.key], times[queue.key] = nil, nil
        end
        regrowth:OnLoad({ timers = timers })
    end
end
