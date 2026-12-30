-- Attach adventure state after ShardWorldIndex installs its lifecycle patch.

GLOBAL.setfenv(1, GLOBAL)

local populate_world_hooked = false

local function BuildAdventureSnapshot(state)
    if type(state) ~= "table" or state.kind ~= "adventure" or state.active ~= true then
        return nil
    end

    local chapter_count = state.total_chapters
    if chapter_count == nil and type(state.level_sequence) == "table" then
        chapter_count = #state.level_sequence
    end

    return
    {
        active = true,
        secondary = state.secondary == true,
        chapter = state.chapter,
        chapter_count = chapter_count,
        preset = state.current_preset,
    }
end

local function GetAdventureSnapshot(savedata)
    local topology = savedata ~= nil and savedata.map ~= nil and savedata.map.topology or nil
    local snapshot = BuildAdventureSnapshot(topology ~= nil and topology.world_index_state or nil)
    if snapshot == nil then
        local state = ShardGameIndex ~= nil and ShardGameIndex.adventure ~= nil and
            ShardGameIndex.adventure:GetState() or nil
        snapshot = BuildAdventureSnapshot(state)
    end

    return snapshot
end

local function GetRuntimeAdventureSnapshot(inst, fallback)
    if inst ~= nil and inst.ismastersim then
        local manager = ShardGameIndex ~= nil and ShardGameIndex.adventure or nil
        if manager ~= nil then
            return BuildAdventureSnapshot(manager:GetState())
        end
        return fallback
    end

    local adventure = inst ~= nil and inst.net ~= nil and inst.net.components ~= nil and
        inst.net.components.adventure or nil
    if adventure ~= nil then
        return adventure:GetSnapshot()
    end
    return fallback
end

-- Older saves discarded both unregistered objects from MaxwellHome.
-- Use the lock to recover the layout orientation relative to the throne.
local function RestoreCheckmateObjects(ents)
    local throne = ents.maxwellthrone and ents.maxwellthrone[1]
    local lock = ents.maxwelllock and ents.maxwelllock[1]
    if not throne or not lock then
        return
    end
    local scale = TILE_SCALE / 64
    local dx = lock.x > throne.x and scale or -scale
    local dz = lock.z > throne.z and scale or -scale
    -- MaxwellHome object coordinates in Tiled pixels, relative to (2204, 5857).
    if not ents.teleportato_checkmate or not ents.teleportato_checkmate[1] then
        ents.teleportato_checkmate = { { x = throne.x - 29 * dx, z = throne.z + 2332 * dz } }
    end
    if not ents.teleportlocation or not ents.teleportlocation[1] then
        ents.teleportlocation = { { x = throne.x + 117 * dx, z = throne.z - dz } }
    end
end

local function PrepareChapterSettings(savedata)
    local overrides = savedata.map.topology.overrides
    local data = savedata.world_network and savedata.world_network.persistdata
    if overrides.task_set == "WINTER" and type(overrides.weather) == "table" then
        -- Older worlds stored the list of choices instead of an actual mode.
        local weather = data and data.weather
        overrides.weather = weather and weather.precipmode == "always" and "always" or "often"
    end

    local seasons = data and data.seasons
    if overrides.task_set ~= "RAINY" or not seasons or seasons.season ~= "autumn" then
        return
    end

    local days = TUNING.SEASON_LENGTH_FRIENDLY_VERYSHORT
    local elapsed = seasons.elapseddaysinseason or 0
    if not seasons.lengths and elapsed == 0 then
        -- Forest generation starts autumn halfway through a double-length season.
        -- Seed the length too, or ms_setseasonlength will double it again.
        seasons.lengths = { autumn = days, winter = 3, spring = 0, summer = 0 }
        seasons.totaldaysinseason = days
        seasons.remainingdaysinseason = days
        seasons.elapseddaysinseason = 0
    elseif seasons.lengths and seasons.lengths.autumn == days and seasons.totaldaysinseason == 2 * days
        and seasons.remainingdaysinseason == days - elapsed then
        -- Preserve the day reached in an existing first autumn.
        seasons.totaldaysinseason = days
    end
end

local function HookPopulateWorld()
    if populate_world_hooked then
        return
    end

    local level = 2
    while debug.getinfo(level, "f") ~= nil do
        local index = 1
        while true do
            local name, _PopulateWorld = debug.getlocal(level, index)
            if name == nil then
                break
            end

            if name == "PopulateWorld" and type(_PopulateWorld) == "function" then
                local function PopulateWorld(savedata, profile)
                    if savedata == nil then
                        return _PopulateWorld(savedata, profile)
                    end

                    local prefab = assert(Prefabs[savedata.map.prefab], "Failed to find world prefab")
                    local constructor = prefab.fn
                    local is_adventure = savedata.map.topology.overrides.is_adventure
                    if is_adventure then
                        PrepareChapterSettings(savedata)
                    end
                    local adventure_snapshot = GetAdventureSnapshot(savedata)
                    if adventure_snapshot and adventure_snapshot.preset == "ENDING" and savedata.ents then
                        RestoreCheckmateObjects(savedata.ents)
                        require("adventurespawn").RepairEnding(savedata.ents)
                    end
                    local common_postinit, common_scope_fn, common_postinit_index = ToolUtil.GetUpvalue(constructor, "common_postinit")
                    local master_postinit, master_scope_fn, master_postinit_index = ToolUtil.GetUpvalue(constructor, "master_postinit")
                    assert(common_postinit ~= nil, "Failed to find world constructor common_postinit")
                    assert(master_postinit ~= nil, "Failed to find world constructor master_postinit")

                    debug.setupvalue(common_scope_fn, common_postinit_index, function(inst, ...)
                        inst.is_adventure = is_adventure
                        function inst:IsAdventureActive()
                            return GetRuntimeAdventureSnapshot(inst, adventure_snapshot) ~= nil
                        end
                        function inst:GetAdventureChapter()
                            local snapshot = GetRuntimeAdventureSnapshot(inst, adventure_snapshot)
                            return snapshot ~= nil and snapshot.chapter or nil
                        end
                        function inst:GetAdventureChapterCount()
                            local snapshot = GetRuntimeAdventureSnapshot(inst, adventure_snapshot)
                            return snapshot ~= nil and snapshot.chapter_count or nil
                        end
                        function inst:GetAdventurePreset()
                            local snapshot = GetRuntimeAdventureSnapshot(inst, adventure_snapshot)
                            return snapshot ~= nil and snapshot.preset or nil
                        end
                        function inst:IsAdventurePreset(preset)
                            local snapshot = GetRuntimeAdventureSnapshot(inst, adventure_snapshot)
                            return snapshot ~= nil and snapshot.preset == preset
                        end
                        return common_postinit(inst, ...)
                    end)
                    debug.setupvalue(master_scope_fn, master_postinit_index, function(inst, ...)
                        inst.is_adventure = is_adventure
                        function inst:GetSecondaryShardPlayerCount()
                            return ShardWorldIndex:GetSecondaryShardPlayerCount()
                        end
                        return master_postinit(inst, ...)
                    end)

                    local rets = { pcall(_PopulateWorld, savedata, profile) }
                    debug.setupvalue(common_scope_fn, common_postinit_index, common_postinit)
                    debug.setupvalue(master_scope_fn, master_postinit_index, master_postinit)
                    if not rets[1] then
                        error(rets[2], 0)
                    end

                    if TheWorld.ismastersim then
                        local snapshot = GetRuntimeAdventureSnapshot(TheWorld, adventure_snapshot)
                        if snapshot and not snapshot.secondary and TheWorld.ismastershard then
                            require("adventurespawn").Prepare(TheWorld, ShardGameIndex.adventure:GetState(), savedata.ents)
                        end
                        local adventure = TheWorld.net ~= nil and TheWorld.net.components ~= nil and
                            TheWorld.net.components.adventure or nil
                        if adventure ~= nil then
                            adventure:SetSnapshot(snapshot)
                        end
                    end
                    return unpack(rets, 2)
                end

                debug.setlocal(level, index, PopulateWorld)
                populate_world_hooked = true
                return
            end

            index = index + 1
        end
        level = level + 1
    end
end

local _ctor = ShardIndex._ctor
function ShardIndex._ctor(self, ...)
    _ctor(self, ...)
    HookPopulateWorld()
    self.adventure = ShardAdventureIndex(self)
end

local _Load = ShardIndex.Load
local function LoadWorldIndexState(self, callback)
    self.worldindex:LoadSidecar(function(success)
        if success == false then
            callback(false)
            return
        end
        self.adventure:MigrateLoadedState(callback)
    end, "adventure")
end

function ShardIndex:Load(callback)
    _Load(self, function(...)
        local args = { ... }
        LoadWorldIndexState(self, function(success)
            if callback ~= nil then
                if success == false then
                    callback(false)
                else
                    callback(unpack(args))
                end
            end
        end)
    end)
end

local _LoadShardInSlot = ShardIndex.LoadShardInSlot
function ShardIndex:LoadShardInSlot(slot, shard, callback)
    _LoadShardInSlot(self, slot, shard, function(...)
        local args = { ... }
        LoadWorldIndexState(self, function(success)
            if callback ~= nil then
                if success == false then
                    callback(false)
                else
                    callback(unpack(args))
                end
            end
        end)
    end)
end
