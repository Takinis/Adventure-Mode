-- Adventure run manager for ShardIndex.
-- Persistent run data and transition orchestration live in ShardWorldIndex;
-- this class owns chapter rules, adventure player sessions, and shard handlers.

GLOBAL.setfenv(1, GLOBAL)

ShardAdventureIndex = Class(function(self, index)
    self.index = index
    self._return_pending = false
    self._return_callbacks = nil
    self._advance_pending = false
    self._reset_pending = false
    self._reset_callbacks = nil
    self._forwarded_reset_request_id = nil
    self._forwarded_reset_timeout_task = nil
    self._forwarded_return_request_id = nil
    self._forwarded_return_timeout_task = nil
    self._synchronize_pending = false
    self._run_id_migration_pending = false
end)

local ADVENTURE_WORLD_INDEX_FILE_ID = "adventure"
local ADVENTURE_SECONDARY_LEVEL = "ADVENTURE_SECONDARY"
local ADVENTURE_DARKNESS_LEVEL = "DARKNESS"
local ADVENTURE_ENDING_LEVEL = "ENDING"
local ADVENTURE_LEVEL_COUNT = 4
local ADVENTURE_STATE_VERSION = 2
local PUPPET_SYMBOLS = { "foot", "leg" }
local FORWARDED_RESET_TIMEOUT = 150
local FORWARDED_RETURN_TIMEOUT = 150
local adventure_run_serial = 0
local adventure_reset_request_serial = 0
local adventure_return_request_serial = 0

ShardWorldIndex:RegisterWorldIndexFileID(ADVENTURE_WORLD_INDEX_FILE_ID)

local function build_secondary_adventure_target()
    return
    {
        id = ADVENTURE_SECONDARY_LEVEL,
        secondary = ADVENTURE_SECONDARY_LEVEL,
    }
end

local function get_adventure_playlist_level_id(level)
    if type(level) == "table" then
        level = level.id
    end
    return type(level) == "string" and level ~= "" and level or nil
end

local function get_adventure_playlist_level_key(level)
    local id = get_adventure_playlist_level_id(level)
    return id ~= nil and string.upper(id) or nil
end

local function get_adventure_playlist_position(value, default)
    value = tonumber(value)
    return value ~= nil and math.floor(value) or default
end

local function get_adventure_chapter_revision(value, default)
    value = tonumber(value)
    value = value ~= nil and math.floor(value) or default
    return math.max(value, 1)
end

local function get_next_adventure_chapter_revision(run, value)
    local current = get_adventure_chapter_revision(run.chapter_revision, 1)
    if value == nil then
        return current + 1
    end

    value = math.floor(tonumber(value) or 0)
    return value > current and value or nil
end

local function get_adventure_run_id(value)
    return type(value) == "string" and value ~= "" and value or nil
end

local function chapter_arrivals()
    local users = {}
    for _, player in ipairs(AllPlayers) do
        if not player.is_snapshot_user_session and player.userid and player.userid ~= ""
            and not player:HasTag("playerghost") and player.components.health and not player.components.health:IsDead() then
            users[player.userid] = true
        end
    end
    return users
end

-- The native spawner remembers offline users as well as players currently
-- present. A historical visit alone does not establish which shard owns them.
local function home_player_history()
    local spawner = TheWorld and TheWorld.components and TheWorld.components.playerspawner
    local data = spawner and spawner:OnSave()
    return data and deepcopy(data._players_spawned) or nil
end

local function is_forest_adventure_entry_world()
    return not TheWorld.is_adventure and
        ShardWorldIndex:GetRuntimeWorldType() == "forest"
end

local function get_local_living_player_count()
    local count = 0
    for _, player in ipairs(AllPlayers) do
        if player:IsValid() and not player.components.health:IsDead() and
            not player:HasTag("playerghost") then
            count = count + 1
        end
    end
    return count
end

local function validate_forwarded_source_players(opts)
    if opts.require_source_exclusive ~= true then
        return true
    end
    if get_local_living_player_count() > 0 then
        return false
    end
    local source_player_count = math.max(math.floor(tonumber(opts.source_player_count) or 0), 0)
    return ShardWorldIndex:GetSecondaryShardPlayerCount() <= source_player_count
end

local function create_adventure_run_id(index)
    adventure_run_serial = adventure_run_serial + 1
    local session_id = index:GetSession()
    local realtime = type(GetTimeReal) == "function" and tonumber(GetTimeReal()) or 0
    realtime = math.floor(realtime or 0)
    return table.concat({ tostring(session_id), tostring(os.time()), tostring(realtime), tostring(adventure_run_serial) }, ":")
end

local function create_adventure_reset_request_id()
    adventure_reset_request_serial = adventure_reset_request_serial + 1
    local shard_id = TheShard:GetShardId()
    return table.concat({ tostring(shard_id), tostring(os.time()), tostring(adventure_reset_request_serial) }, ":")
end

local function create_adventure_return_request_id()
    adventure_return_request_serial = adventure_return_request_serial + 1
    local shard_id = TheShard:GetShardId()
    return table.concat({ tostring(shard_id), tostring(os.time()), tostring(adventure_return_request_serial) }, ":")
end

-- Shuffle once, then take the first remaining level allowed in each chapter.
local function order_adventure_playlist_levels(levels)
    local pending = shuffledKeys(levels)
    local playlist = {}
    for chapter = 1, ADVENTURE_LEVEL_COUNT do
        for i, key in ipairs(pending) do
            local level = levels[key]
            if level.min_position <= chapter and chapter <= level.max_position then
                playlist[chapter] = level.id
                table.remove(pending, i)
                break
            end
        end
        if not playlist[chapter] then
            return nil, "no eligible adventure level for chapter " .. tostring(chapter)
        end
    end
    return playlist
end

local function build_adventure_playlist(levels)
    local regular_levels = {}
    local seen = {}
    local has_darkness = false
    local has_ending = false

    for _, level in ipairs(levels) do
        local id = get_adventure_playlist_level_id(level)
        local key = get_adventure_playlist_level_key(level)
        if key == ADVENTURE_DARKNESS_LEVEL then
            has_darkness = true
        elseif key == ADVENTURE_ENDING_LEVEL then
            has_ending = true
        elseif id ~= nil and not seen[key] then
            seen[key] = true
            local bounds = type(level) == "table" and level or {}
            table.insert(regular_levels, {
                id = id,
                min_position = get_adventure_playlist_position(bounds.min_playlist_position, 1),
                max_position = get_adventure_playlist_position(bounds.max_playlist_position, ADVENTURE_LEVEL_COUNT),
            })
        end
    end

    if not has_darkness or not has_ending then
        local missing = not has_darkness and ADVENTURE_DARKNESS_LEVEL or ADVENTURE_ENDING_LEVEL
        return nil, "missing terminal adventure level " .. missing
    end

    local playlist, reason = order_adventure_playlist_levels(regular_levels)
    if not playlist then
        return nil, reason
    end

    table.insert(playlist, ADVENTURE_DARKNESS_LEVEL)
    table.insert(playlist, ADVENTURE_ENDING_LEVEL)
    return playlist
end

-- Resolve the rolls before ShardWorldIndex writes the generation target.
-- Generation retries and subsequent loads then use the same scalar overrides.
local function adventure_target(preset)
    local id = get_adventure_playlist_level_key(preset)
    local level = preset
    if id == "WINTER" or id == "ISLANDHOP" then
        level = type(preset) == "table" and deepcopy(preset) or { id = preset }
        local overrides = level.overrides or (level.level_options and level.level_options.overrides) or {}
        level.overrides = overrides
        if id == "WINTER" then
            if overrides.weather == nil or type(overrides.weather) == "table" then
                overrides.weather = GetRandomItem({ "always", "often" })
            end
            if overrides.carrot == nil and overrides.berrybush == nil then
                local resource = GetRandomItem({ "carrot", "berrybush" })
                overrides[resource] = GetRandomItem({ "never", "rare" })
            end
        elseif overrides.weather == nil then
            overrides.weather = GetRandomItem({ "rare", "default", "often" })
        end
    end
    return { type = "generated", level = level, world_type = "adventure", cleanup_on_return = true }
end

local function normalize_adventure_playlist(level_sequence)
    if type(level_sequence) ~= "table" then
        return nil, "level_sequence must be a table"
    end

    local normalized = {}
    for i = 1, #level_sequence do
        local level = level_sequence[i]
        if get_adventure_playlist_level_id(level) == nil then
            return nil, "invalid level id at position " .. tostring(i)
        end

        table.insert(normalized, level)
    end

    return normalized
end

local function NOOP()
end

local function read_sidecar(index, cb)
    cb = cb or NOOP
    index.worldindex:ReadSidecar(cb, ADVENTURE_WORLD_INDEX_FILE_ID)
end

local function write_sidecar(index, data, cb)
    cb = cb or NOOP
    index.worldindex:WriteSidecar(data, cb, ADVENTURE_WORLD_INDEX_FILE_ID)
end

local pending_adventure_saves = setmetatable({}, { __mode = "k" })
local ADVENTURE_SAVE_RETRY_LIMIT = 3

local function queue_sidecar_save(index, run)
    local pending = pending_adventure_saves[index]
    if pending == nil then
        pending = { running = false, dirty = false, retries = 0 }
        pending_adventure_saves[index] = pending
    end
    pending.run = run
    pending.dirty = true
    if pending.running then
        return
    end

    local function save_latest()
        if index.worldindex:GetState(ADVENTURE_WORLD_INDEX_FILE_ID) ~= pending.run then
            pending_adventure_saves[index] = nil
            return
        end
        pending.running = true
        pending.dirty = false
        write_sidecar(index, pending.run, function(success)
            pending.running = false
            if success then
                pending.retries = 0
            else
                pending.retries = pending.retries + 1
                pending.dirty = true
                print("[Adventure Mode] Failed to save adventure state.")
            end

            if not pending.dirty then
                pending_adventure_saves[index] = nil
                return
            end
            if pending.retries >= ADVENTURE_SAVE_RETRY_LIMIT then
                print("[Adventure Mode] Adventure state save retry limit reached.")
                pending_adventure_saves[index] = nil
                return
            end
            if TheWorld ~= nil then
                TheWorld:DoStaticTaskInTime(1, save_latest)
            else
                save_latest()
            end
        end)
    end
    save_latest()
end

local function ensure_adventure_run_id(index, run)
    local changed = false
    if run ~= nil and run.active == true and get_adventure_run_id(run.run_id) == nil and
        ShardWorldIndex:IsMasterShard() and (TheNet == nil or TheNet:GetIsMasterSimulation()) then
        run.run_id = create_adventure_run_id(index)
        run.updated_at = os.time()
        changed = true
    end
    return run, changed
end

local player_starting_inventory = {}

local function cache_adventure_player_session(index, inst, mark_late_joiner)
    if inst.is_snapshot_user_session or inst.userid == nil or inst.userid == "" or index.world_index_transition_running then
        return
    end

    local run = index.worldindex:GetState(ADVENTURE_WORLD_INDEX_FILE_ID)
    if run == nil or not run.active or run.secondary then
        return
    end

    if mark_late_joiner and (run.participants == nil or not run.participants[inst.userid]) then
        run.late_joiners = run.late_joiners or {}
        run.late_joiners[inst.userid] = true
    end

    local session = ShardWorldIndex:GetPlayerSaveSession(inst)
    if session == nil then
        return
    end

    run.adventure_player_sessions = run.adventure_player_sessions or {}
    local replaced = false
    for i, existing in ipairs(run.adventure_player_sessions) do
        if existing.userid == inst.userid then
            run.adventure_player_sessions[i] = session
            replaced = true
            break
        end
    end
    if not replaced then
        table.insert(run.adventure_player_sessions, session)
    end

    run.updated_at = os.time()
    queue_sidecar_save(index, run)
end

local function give_adventure_first_chapter_start_inv(index, inst)
    local run = index.worldindex:GetState(ADVENTURE_WORLD_INDEX_FILE_ID)
    if run == nil or
        not run.active or
        run.chapter ~= 1 or
        not run.first_chapter_start_inv_pending or
        inst.userid == nil or
        inst.userid == "" then
        return
    end

    if run.participants == nil or not run.participants[inst.userid] then
        return
    end

    run.first_chapter_start_inv_given = run.first_chapter_start_inv_given or {}
    if run.first_chapter_start_inv_given[inst.userid] then
        return
    end

    run.first_chapter_start_inv_given[inst.userid] = true
    run.updated_at = os.time()
    write_sidecar(index, run, function(saved)
        if not saved then
            run.first_chapter_start_inv_given[inst.userid] = nil
            print("[Adventure Mode] Failed to persist first chapter starting inventory state.")
            return
        end
        if not inst:IsValid() then
            run.first_chapter_start_inv_given[inst.userid] = nil
            queue_sidecar_save(index, run)
            return
        end

        local items = player_starting_inventory[inst.prefab]
        if items ~= nil and #items > 0 then
            require("prefabs/player_common_extensions").GivePlayerStartingItems(inst, items, nil)
        end
    end)
end

local function restart_current_slot_after_shard_rpc(index, extra_params)
    extra_params = extra_params or {}
    if extra_params.adventure_transition ~= nil then
        extra_params.world_index_transition = extra_params.world_index_transition or extra_params.adventure_transition
        extra_params.world_index_file_id = ADVENTURE_WORLD_INDEX_FILE_ID
    end
    index.worldindex:RestartCurrentSlotAfterShardRPC(extra_params)
end

local function apply_adventure_world_index_options(run)
    if run == nil then
        return false
    end

    local changed = false
    local values =
    {
        managed_externally = true,
        adventure_state_version = ADVENTURE_STATE_VERSION,
        allow_unknown_world_type = true,
        allow_current_world_target = true,
        track_player_positions = false,
        collected_player_sessions_field = "adventure_player_sessions",
    }
    for key, value in pairs(values) do
        if run[key] ~= value then
            run[key] = value
            changed = true
        end
    end
    return changed
end

local function begin_adventure_world_index(index, opts, cb)
    local worldindex = index.worldindex
    local active_state = worldindex:GetState()
    if active_state == nil or active_state.active ~= true then
        worldindex:BeginWorldIndex(opts, cb)
        return
    end

    worldindex:SuspendActiveWorldIndex("adventure_begin", function(parent_state, suspended)
        if not suspended then
            cb(false)
            return
        end

        opts.state = deepcopy(opts.state)
        opts.state.parent_world_index_state = deepcopy(parent_state)
        worldindex:BeginWorldIndex(opts, function(success)
            if success then
                cb(true)
                return
            end
            worldindex:ResumeSuspendedWorldIndex(parent_state, function()
                cb(false)
            end)
        end)
    end)
end

local function has_current_adventure_maxwell_intro_played(run)
    local chapter = run ~= nil and run.chapter or nil
    local played_chapters = run ~= nil and run.maxwell_intro_played_chapters or nil
    local played = type(played_chapters) == "table" and played_chapters[chapter] or nil
    return run ~= nil and
        run.active == true and
        chapter ~= nil and
        (played == true or type(played) == "table" and next(played) ~= nil)
end

local function get_maxwell_throne_puppet_record(record)
    if type(record) ~= "table" then
        return nil
    end

    local character = record.character
    if type(character) ~= "string" or character == "" then
        return nil
    end

    local build = record.build
    if type(build) ~= "string" or build == "" then
        build = character
    end

    local skins = record.skins
    if type(skins) == "table" then
        skins =
        {
            base = type(skins.base) == "string" and skins.base or "",
            body = type(skins.body) == "string" and skins.body or "",
            hand = type(skins.hand) == "string" and skins.hand or "",
            legs = type(skins.legs) == "string" and skins.legs or "",
            feet = type(skins.feet) == "string" and skins.feet or "",
            mode = type(skins.mode) == "string" and skins.mode or "",
            monkey_curse = type(skins.monkey_curse) == "string" and skins.monkey_curse or "",
        }
        if skins.base == "" and
            skins.body == "" and
            skins.hand == "" and
            skins.legs == "" and
            skins.feet == "" and
            skins.mode == "" and
            skins.monkey_curse == "" then
            skins = nil
        else
            skins.mode = skins.mode ~= "" and skins.mode or "normal_skin"
        end
    else
        skins = nil
    end

    local symbols = {}
    for _, target in ipairs(PUPPET_SYMBOLS) do
        local data = type(record.symbols) == "table" and record.symbols[target] or nil
        if type(data) == "table" and type(data.build) == "number" and type(data.symbol) == "number" then
            symbols[target] =
            {
                build = data.build,
                symbol = data.symbol,
                skin = data.skin == true,
            }
        end
    end
    symbols = next(symbols) ~= nil and symbols or nil

    return
    {
        character = character,
        build = build,
        userid = type(record.userid) == "string" and record.userid or nil,
        skins = skins,
        symbols = symbols,
    }
end

function ShardAdventureIndex:CachePlayerSession(inst, mark_late_joiner)
    cache_adventure_player_session(self.index, inst, mark_late_joiner)
end

function ShardAdventureIndex:OnPlayerActivated(inst)
    cache_adventure_player_session(self.index, inst, true)
    give_adventure_first_chapter_start_inv(self.index, inst)
end

function ShardAdventureIndex:OnPlayerDeactivated(inst)
    cache_adventure_player_session(self.index, inst, false)
end

function ShardAdventureIndex:RememberStartingInventory(inst)
    if inst.starting_inventory ~= nil then
        player_starting_inventory[inst.prefab] = deepcopy(inst.starting_inventory)
    end
end

function ShardAdventureIndex:BuildPlaylist()
    local Levels = require("map/levels")
    local registered_levels = {}
    for _, level_entry in ipairs(Levels.GetLevelList(LEVELTYPE.ADVENTURE)) do
        local level_id = level_entry.data
        -- GetLevelList also appends custom presets regardless of level type.
        if Levels.GetTypeForLevelID(level_id) == LEVELTYPE.ADVENTURE then
            local level = Levels.GetDataForLevelID(level_id)
            if level ~= nil then
                table.insert(registered_levels, level)
            end
        end
    end

    local playlist, error_message = build_adventure_playlist(registered_levels)
    if playlist == nil then
        print("[Adventure Mode] Cannot build playlist: " .. tostring(error_message) .. ".")
        return nil
    end

    print("[Adventure Mode] Built adventure playlist.")
    for i = 1, #playlist do
        print("  Chapter " .. tostring(i) .. ": " .. tostring(playlist[i]))
    end

    return playlist
end

function ShardAdventureIndex:IsActive()
    local run = self.index.worldindex:GetState(ADVENTURE_WORLD_INDEX_FILE_ID)
    return run ~= nil and run.active == true
end

function ShardAdventureIndex:GetState()
    return self.index.worldindex:GetState(ADVENTURE_WORLD_INDEX_FILE_ID)
end

function ShardAdventureIndex:EnsureRunID()
    local run, changed = ensure_adventure_run_id(self.index, self:GetState())
    self._run_id_migration_pending = self._run_id_migration_pending or changed
    return run
end

function ShardAdventureIndex:MigrateLoadedState(cb)
    cb = cb or NOOP
    local function migrate()
        local run, changed = ensure_adventure_run_id(self.index, self:GetState())
        changed = apply_adventure_world_index_options(run) or changed
        self._run_id_migration_pending = self._run_id_migration_pending or changed
        if run == nil or not self._run_id_migration_pending then
            cb(true)
            return
        end

        write_sidecar(self.index, run, function(success)
            if success then
                self._run_id_migration_pending = false
            else
                print("[Adventure Mode] Failed to persist the migrated adventure state.")
            end
            cb(success == true)
        end)
    end

    local run = self:GetState()
    if run ~= nil and run.active ~= true and
        type(run.return_pending) == "table" then
        self.index.worldindex:RestoreParentWorldIndex(run, function(success)
            if success then
                migrate()
            else
                print("[Adventure Mode] Failed to restore the parent world index.")
                cb(false)
            end
        end)
        return
    end

    migrate()
end

function ShardAdventureIndex:GetSecondarySyncData()
    local run = self:EnsureRunID()
    if run == nil or not run.active then
        return { active = false }
    end
    return
    {
        active = true,
        run_id = run.run_id,
        chapter = run.chapter,
        chapter_revision = get_adventure_chapter_revision(run.chapter_revision, 1),
        sequence_id = run.sequence_id,
        level_sequence = deepcopy(run.level_sequence),
    }
end

function ShardAdventureIndex:SynchronizeSecondary(data, cb, continuing)
    cb = cb or NOOP
    if not continuing then
        if self._synchronize_pending then
            cb(false, false)
            return false
        end

        self._synchronize_pending = true
        local completed = false
        local on_complete = cb
        cb = function(...)
            if completed then
                return
            end
            completed = true
            self._synchronize_pending = false
            on_complete(...)
        end
    end

    data = type(data) == "table" and data or {}
    local index = self.index

    local function get_running_session_id()
        return TheWorld ~= nil and TheWorld.meta ~= nil and
            TheWorld.meta.session_identifier or nil
    end

    local function needs_restart_for_state(run)
        if type(run) ~= "table" then
            return false
        end

        local running_session_id = get_running_session_id()
        if run.active == true then
            return type(run.pending_generation) == "table" or
                run.current_session_id == nil or run.current_session_id == "" or
                running_session_id ~= nil and running_session_id ~= "" and
                    run.current_session_id ~= running_session_id
        end

        local home = run.home or run.main
        local home_session_id = home ~= nil and home.session_id or nil
        return home_session_id ~= nil and home_session_id ~= "" and
            running_session_id ~= nil and running_session_id ~= "" and
            home_session_id ~= running_session_id
    end

    local function clear_completed_transaction(run, done)
        local transaction = run ~= nil and run.secondary_transition or nil
        if type(transaction) == "table" then
            if type(transaction.request_id) ~= "string" or transaction.request_id == "" then
                done(false, false, nil)
                return
            end

            if transaction.status == "committed" then
                local restart_required = needs_restart_for_state(run)
                index.worldindex:FinalizeSecondaryTransition(
                    transaction.request_id,
                    transaction.file_id or ADVENTURE_WORLD_INDEX_FILE_ID,
                    function(finalized)
                        local retry_required = finalized ~= true
                        done(
                            finalized == true,
                            restart_required or retry_required,
                            retry_required and transaction.request_id or nil
                        )
                    end
                )
            else
                local original_index = type(transaction.original_index) == "table" and
                    transaction.original_index or nil
                local original_session_id = original_index ~= nil and original_index.session_id or nil
                local running_session_id = get_running_session_id()
                local restart_required = original_session_id ~= nil and original_session_id ~= "" and
                    running_session_id ~= nil and running_session_id ~= "" and
                    original_session_id ~= running_session_id
                index.worldindex:AbortPreparedSecondaryTransition(
                    transaction.request_id,
                    transaction.file_id or ADVENTURE_WORLD_INDEX_FILE_ID,
                    function(restored)
                        local retry_required = restored ~= true
                        done(
                            restored == true,
                            restart_required or retry_required,
                            retry_required and transaction.request_id or nil
                        )
                    end
                )
            end
            return
        end

        local cleanup_session_id = run ~= nil and run.deferred_cleanup_session_id or nil
        if run == nil or (run.secondary_transition == nil and cleanup_session_id == nil) then
            done(true, false, nil)
            return
        end

        run.secondary_transition = nil
        run.deferred_cleanup_session_id = nil
        write_sidecar(index, run, function(saved)
            if saved and cleanup_session_id ~= nil and cleanup_session_id ~= "" and run.main ~= nil then
                ShardWorldIndex:DeleteSessionIfNotHome(cleanup_session_id, run.main.session_id)
            end
            done(saved == true, false, nil)
        end)
    end

    read_sidecar(index, function(run, read_success)
        if read_success == false then
            cb(false, false)
            return
        end
        if run ~= nil and type(run.secondary_transition) == "table" then
            clear_completed_transaction(run, function(success, restart_required, retry_id)
                if not success or restart_required then
                    cb(success, restart_required, retry_id)
                else
                    self:SynchronizeSecondary(data, cb, true)
                end
            end)
            return
        end

        local is_active = run ~= nil and run.active == true

        if data.active ~= true then
            if not is_active then
                clear_completed_transaction(run, function(success, restart_required, retry_id)
                    cb(success, restart_required or success and needs_restart_for_state(run), retry_id)
                end)
                return
            end
            self:ReturnToMainWorld("resync", function(success)
                cb(success == true, success == true)
            end)
            return
        end

        local level_sequence, sequence_error = normalize_adventure_playlist(data.level_sequence)
        local chapter = math.floor(tonumber(data.chapter) or 0)
        local chapter_revision = math.floor(tonumber(data.chapter_revision) or 1)
        if level_sequence == nil or chapter < 1 or chapter > #level_sequence or chapter_revision < 1 then
            print("[Adventure Mode] Cannot synchronize secondary adventure: "..tostring(sequence_error or "invalid chapter")..".")
            cb(false, false)
            return
        end

        local run_id = get_adventure_run_id(run ~= nil and run.run_id or nil)
        local synced_run_id = get_adventure_run_id(data.run_id)
        -- One-sided run IDs identify a stale pre-run-id shard, even when chapter counters match.
        local same_run = (synced_run_id ~= nil and run_id == synced_run_id) or
            (synced_run_id == nil and run_id == nil)
        if is_active and same_run and
            run.sequence_id == (data.sequence_id or "default") and
            run.chapter == chapter and
            get_adventure_chapter_revision(run.chapter_revision, 1) == chapter_revision then
            clear_completed_transaction(run, function(success, restart_required, retry_id)
                cb(success, restart_required or success and needs_restart_for_state(run), retry_id)
            end)
            return
        end

        local opts =
        {
            level_sequence = level_sequence,
            chapter = chapter,
            chapter_revision = chapter_revision,
            sequence_id = data.sequence_id,
            run_id = synced_run_id,
        }
        local function begin()
            self:BeginSecondary(opts, function(success)
                cb(success == true, success == true)
            end)
        end

        if is_active then
            self:ReturnToMainWorld("resync", function(success)
                if success then
                    begin()
                else
                    cb(false, false)
                end
            end)
        else
            begin()
        end
    end)
    return true
end

function ShardAdventureIndex:IsSynchronizingSecondary()
    return self._synchronize_pending == true
end

local function get_throne_occupant(run)
    if not run then
        return nil
    end
    -- A deferred return can roll back to the same playable chapter.
    if not run.active and run.return_reason == "maxwellthrone" and run.throne_replacement then
        return get_maxwell_throne_puppet_record(run.throne_replacement)
    end
    return get_maxwell_throne_puppet_record(run.maxwell_throne_puppet)
end

function ShardAdventureIndex:GetMaxwellThronePuppet()
    return get_throne_occupant(self.index.worldindex:GetState(ADVENTURE_WORLD_INDEX_FILE_ID))
end

function ShardAdventureIndex:SetMaxwellThronePuppet(record)
    local run = self.index.worldindex:GetState(ADVENTURE_WORLD_INDEX_FILE_ID)
    if run == nil then
        return false
    end

    local puppet = get_maxwell_throne_puppet_record(record)
    if puppet == nil then
        return false
    end

    run.throne_replacement = nil
    run.maxwell_throne_puppet = puppet
    run.updated_at = os.time()
    queue_sidecar_save(self.index, run)
    return true
end

function ShardAdventureIndex:IsCurrentMaxwellIntroPlayed()
    local run = self.index.worldindex:GetState(ADVENTURE_WORLD_INDEX_FILE_ID)
    return has_current_adventure_maxwell_intro_played(run)
end

function ShardAdventureIndex:MarkCurrentMaxwellIntroPlayed()
    local run = self.index.worldindex:GetState(ADVENTURE_WORLD_INDEX_FILE_ID)
    local chapter = run ~= nil and run.chapter or nil
    if run == nil or not run.active or chapter == nil then
        return false
    end

    run.maxwell_intro_played_chapters = run.maxwell_intro_played_chapters or {}
    if run.maxwell_intro_played_chapters[chapter] == true then
        return true
    end

    run.maxwell_intro_played_chapters[chapter] = true
    run.updated_at = os.time()
    queue_sidecar_save(self.index, run)
    return true
end

function ShardAdventureIndex:Begin(opts, cb)
    local index = self.index
    local worldindex = index.worldindex
    local level_sequence = opts.level_sequence
    local initial_chapter = opts.chapter

    local first_preset = ShardWorldIndex:GetLevelForShard(level_sequence[initial_chapter], worldindex:GetIndexShard())
    local function begin_with_previous_run(previous_run)
        local main_player_sessions = opts.player_sessions or ShardWorldIndex:CollectPlayerSessions()
        local initial_player_sessions = ShardWorldIndex:GetCharacterOnlySessions(main_player_sessions)
        local run =
        {
            active = true,
            kind = "adventure",
            file_id = ADVENTURE_WORLD_INDEX_FILE_ID,
            reason = "begin",
            run_id = opts.run_id,
            sequence_id = opts.sequence_id or "default",
            slot = index:GetSlot(),
            shard = worldindex:GetIndexShard(),
            started_at = os.time(),
            updated_at = os.time(),

            level_sequence = deepcopy(level_sequence),
            chapter = initial_chapter,
            chapter_revision = get_adventure_chapter_revision(opts.chapter_revision, 1),
            current_preset = first_preset,
            current_session_id = nil,
            player_sessions = initial_player_sessions,
            chapter_start_player_sessions = initial_player_sessions or {},
            participants = ShardWorldIndex:SessionsToUseridMap(main_player_sessions),
            home_player_history = home_player_history(),
            chapter_arrivals = chapter_arrivals(),
            late_joiners = {},
            adventure_player_sessions = {},
            first_chapter_start_inv_pending = initial_chapter == 1,
            first_chapter_start_inv_given = {},
            maxwell_intro_played_chapters = {},
            maxwell_throne_puppet = get_throne_occupant(previous_run),
        }
        apply_adventure_world_index_options(run)

        begin_adventure_world_index(index, {
            kind = "adventure",
            reason = "begin",
            sequence_id = run.sequence_id,
            target = adventure_target(first_preset),
            file_id = ADVENTURE_WORLD_INDEX_FILE_ID,
            reuse_existing = false,
            level_sequence = level_sequence,
            chapter = initial_chapter,
            keep_session = true,
            player_sessions = main_player_sessions,
            fallback_player_sessions = false,
            return_position = opts.return_position,
            state = run,
            allow_unknown_world_type = true,
            allow_current_world_target = true,
        }, function(success)
            cb(success)
        end)
    end

    local previous_run = worldindex:GetState(ADVENTURE_WORLD_INDEX_FILE_ID)
    if previous_run ~= nil then
        begin_with_previous_run(previous_run)
    else
        read_sidecar(index, function(previous_run, read_success)
            if read_success == false then
                cb(false)
                return
            end
            begin_with_previous_run(previous_run)
        end)
    end
end

function ShardAdventureIndex:BeginSecondary(opts, cb)
    local index = self.index
    local worldindex = index.worldindex
    cb = cb or NOOP

    if self:IsActive() then
        print("[Adventure Mode] Secondary adventure already active.")
        cb(false)
        return
    end

    local level_sequence = opts.level_sequence
    local initial_chapter = opts.chapter

    local first_preset = ADVENTURE_SECONDARY_LEVEL
    local first_target = build_secondary_adventure_target()
    local run =
    {
        active = true,
        kind = "adventure",
        file_id = ADVENTURE_WORLD_INDEX_FILE_ID,
        secondary = true,
        reason = "begin",
        run_id = get_adventure_run_id(opts.run_id),
        sequence_id = opts.sequence_id or "default",
        slot = index:GetSlot(),
        shard = worldindex:GetIndexShard(),
        started_at = os.time(),
        updated_at = os.time(),

        level_sequence = deepcopy(level_sequence),
        chapter = initial_chapter,
        chapter_revision = get_adventure_chapter_revision(opts.chapter_revision, 1),
        current_preset = first_preset,
        current_session_id = nil,
        home_player_history = home_player_history(),
        player_sessions = nil,
        adventure_player_sessions = {},
        first_chapter_start_inv_pending = false,
        first_chapter_start_inv_given = {},
        maxwell_intro_played_chapters = {},
        secondary_transition = deepcopy(opts.secondary_transition),
    }
    apply_adventure_world_index_options(run)

    begin_adventure_world_index(index, {
        kind = "adventure",
        reason = "begin",
        sequence_id = run.sequence_id,
        target = { type = "generated", level = first_target, world_type = "adventure", cleanup_on_return = true },
        file_id = ADVENTURE_WORLD_INDEX_FILE_ID,
        reuse_existing = false,
        level_sequence = level_sequence,
        chapter = initial_chapter,
        keep_session = true,
        state = run,
        allow_unknown_world_type = true,
        allow_current_world_target = true,
    }, function(success)
        cb(success)
    end)
end

local function revive_player_session(session)
    local out = deepcopy(session)
    if type(out) ~= "table" or type(out.data) ~= "string" then
        return out
    end

    local success, record = RunInSandboxSafe(out.data)
    local player_data = success and type(record) == "table" and record.data or nil
    if type(player_data) ~= "table" then
        return out
    end

    local health_data = type(player_data.health) == "table" and player_data.health or nil
    local health = health_data ~= nil and tonumber(health_data.health) or nil
    local health_percent = health_data ~= nil and tonumber(health_data.percent) or nil
    local is_dead = player_data.is_ghost == true or
        health ~= nil and health <= 0 or
        health == nil and health_percent ~= nil and health_percent <= 0
    if not is_dead then
        return out
    end

    player_data.is_ghost = nil
    player_data.death_posx = nil
    player_data.death_posy = nil
    player_data.death_posz = nil
    player_data.death_shardid = nil
    player_data.health = health_data or {}
    player_data.health.health = nil
    player_data.health.percent = 1
    out.data = DataDumper(record, nil, BRANCH ~= "dev")
    return out
end

local function revive_player_sessions(sessions)
    local revived = {}
    for _, session in ipairs(sessions or {}) do
        local restored = revive_player_session(session)
        if restored ~= nil then
            table.insert(revived, restored)
        end
    end
    return #revived > 0 and revived or nil
end

local function prepare_chapter_sessions(sessions)
    local result = deepcopy(sessions) or {}
    for _, session in ipairs(result) do
        local ok, record = RunInSandboxSafe(session.data or "")
        if ok and type(record) == "table" and type(record.data) == "table" then
            local data = record.data
            if not data.is_ghost then
                -- Apply percentage floors after the destination character has loaded its stats.
                data.adventure_chapter_arrival = true
                if data.health then
                    data.health.penalty = nil
                end
                if data.temperature then
                    data.temperature.current = 30
                end
                session.data = DataDumper(record, nil, BRANCH ~= "dev")
            end
        end
    end
    return result
end

local function get_current_chapter_start_player_sessions(run, opts)
    if type(opts.player_sessions) == "table" and #opts.player_sessions > 0 then
        return revive_player_sessions(opts.player_sessions)
    end

    local current = ShardWorldIndex:CollectPlayerSessions()
    local current_sessions = revive_player_sessions(
        ShardWorldIndex:MergeSessionLists(current, run.adventure_player_sessions)
    )
    local character_fallback = ShardWorldIndex:GetCharacterOnlySessions(
        ShardWorldIndex:MergeSessionLists(current_sessions, run.main ~= nil and run.main.player_sessions or nil)
    )
    local fallback_sessions = ShardWorldIndex:MergeSessionLists(current_sessions, character_fallback)
    if type(run.chapter_start_player_sessions) == "table" and #run.chapter_start_player_sessions > 0 then
        return ShardWorldIndex:MergeSessionLists(
            revive_player_sessions(run.chapter_start_player_sessions),
            fallback_sessions
        )
    end

    return fallback_sessions
end

-- Advance to the next chapter in the sequence, generating a fresh world. If the
-- current chapter is the last one, return to the main world instead.
function ShardAdventureIndex:Advance(opts, cb)
    local index = self.index
    local worldindex = index.worldindex
    local run = worldindex:GetState(ADVENTURE_WORLD_INDEX_FILE_ID)
    local next_chapter = opts.chapter
    local next_preset = ShardWorldIndex:GetLevelForShard(run.level_sequence[next_chapter], worldindex:GetIndexShard())
    local next_player_sessions
    if opts.travel then
        if opts.travel:CanAdvance(opts.roster) then
            next_player_sessions = opts.travel.inst.components.teleportatostore:BuildPlayerSessions()
        end
        if not next_player_sessions then
            cb(false)
            return
        end
    else
        local sessions = opts.player_sessions or ShardWorldIndex:CollectPlayerSessions()
        next_player_sessions = ShardWorldIndex:MergeSessionLists(sessions, run.adventure_player_sessions)
    end
    local next_revision = opts.chapter_revision
    local next_player_snapshot = prepare_chapter_sessions(next_player_sessions)
    local pending_generation =
    {
        reason = "advance",
        chapter = next_chapter,
        current_preset = next_preset,
        player_sessions = next_player_snapshot,
        cleanup_session_id = run.current_session_id,
        file_id = ADVENTURE_WORLD_INDEX_FILE_ID,
        state =
        {
            chapter_revision = next_revision,
            chapter_start_player_sessions = next_player_snapshot,
            chapter_arrivals = chapter_arrivals(),
            adventure_player_sessions = next_player_snapshot,
            first_chapter_start_inv_pending = false,
        },
    }

    worldindex:QueueNextWorld({
        target = adventure_target(next_preset),
        file_id = ADVENTURE_WORLD_INDEX_FILE_ID,
        reuse_existing = false,
        chapter = next_chapter,
        keep_session = true,
        pending_generation = pending_generation,
    }, function(success, chapter)
        cb(success, chapter)
    end)
end

function ShardAdventureIndex:AdvanceSecondary(opts, cb)
    local index = self.index
    local worldindex = index.worldindex
    local run = worldindex:GetState(ADVENTURE_WORLD_INDEX_FILE_ID)
    local next_chapter = opts.chapter
    local next_preset = ADVENTURE_SECONDARY_LEVEL
    local next_target = build_secondary_adventure_target()
    local next_revision = opts.chapter_revision
    local pending_generation =
    {
        reason = "advance",
        chapter = next_chapter,
        current_preset = next_preset,
        player_sessions = nil,
        cleanup_session_id = run.current_session_id,
        file_id = ADVENTURE_WORLD_INDEX_FILE_ID,
        state =
        {
            chapter_revision = next_revision,
            first_chapter_start_inv_pending = false,
        },
        clear_fields = { "adventure_player_sessions" },
    }

    worldindex:QueueNextWorld({
        target = { type = "generated", level = next_target, world_type = "adventure", cleanup_on_return = true },
        file_id = ADVENTURE_WORLD_INDEX_FILE_ID,
        reuse_existing = false,
        chapter = next_chapter,
        keep_session = true,
        pending_generation = pending_generation,
    }, function(success, chapter)
        cb(success, chapter)
    end)
end

function ShardAdventureIndex:ResetCurrentChapter(opts, cb)
    local index = self.index
    local worldindex = index.worldindex
    local run = worldindex:GetState(ADVENTURE_WORLD_INDEX_FILE_ID)
    local chapter = opts.chapter
    local next_revision = opts.chapter_revision
    local player_sessions = get_current_chapter_start_player_sessions(run, opts)
    local preset = ShardWorldIndex:GetLevelForShard(run.level_sequence[chapter], worldindex:GetIndexShard())
    local chapter_player_snapshot = deepcopy(player_sessions) or {}
    local pending_state =
    {
        chapter_revision = next_revision,
        chapter_start_player_sessions = chapter_player_snapshot,
        chapter_arrivals = chapter_arrivals(),
        adventure_player_sessions = chapter_player_snapshot,
        first_chapter_start_inv_pending = chapter == 1,
    }
    if chapter == 1 then
        pending_state.first_chapter_start_inv_given = {}
    end

    worldindex:QueueNextWorld({
        target = adventure_target(preset),
        file_id = ADVENTURE_WORLD_INDEX_FILE_ID,
        reuse_existing = false,
        chapter = chapter,
        keep_session = true,
        pending_generation =
        {
            reason = "reset",
            chapter = chapter,
            current_preset = preset,
            player_sessions = chapter_player_snapshot,
            cleanup_session_id = run.current_session_id,
            file_id = ADVENTURE_WORLD_INDEX_FILE_ID,
            state = pending_state,
        },
    }, function(success, current_chapter)
        cb(success, current_chapter)
    end)
end

function ShardAdventureIndex:ResetCurrentChapterSecondary(opts, cb)
    local index = self.index
    local worldindex = index.worldindex
    local run = worldindex:GetState(ADVENTURE_WORLD_INDEX_FILE_ID)
    local chapter = opts.chapter
    local next_revision = opts.chapter_revision
    local preset = ADVENTURE_SECONDARY_LEVEL
    local target = build_secondary_adventure_target()
    worldindex:QueueNextWorld({
        target = { type = "generated", level = target, world_type = "adventure", cleanup_on_return = true },
        file_id = ADVENTURE_WORLD_INDEX_FILE_ID,
        reuse_existing = false,
        chapter = chapter,
        keep_session = true,
        pending_generation =
        {
            reason = "reset",
            chapter = chapter,
            current_preset = preset,
            player_sessions = nil,
            cleanup_session_id = run.current_session_id,
            file_id = ADVENTURE_WORLD_INDEX_FILE_ID,
            state =
            {
                chapter_revision = next_revision,
                first_chapter_start_inv_pending = false,
            },
            clear_fields = { "adventure_player_sessions" },
        },
    }, function(success, current_chapter)
        cb(success, current_chapter)
    end)
end

function ShardAdventureIndex:Complete(cb)
    return self:AdvanceShard(cb)
end

-- Carry the unlocker's home belongings and shared progress across the character change.
-- Character-specific components, skills and skins belong to the old prefab.
local function exchange_throne_character(sessions, userid, character)
    local result = {}
    local found = false
    for i, session in ipairs(sessions or {}) do
        result[i] = session
        if session.userid == userid then
            local ok, record = RunInSandboxSafe(session.data or "")
            if not ok or type(record) ~= "table" then
                return nil
            end
            found = true
            if record.prefab ~= character then
                local old = record.data or {}
                record.prefab = character
                record.skinname, record.skin_id, record.alt_skin_ids = nil, nil, nil
                record.data = {
                    age = old.age,
                    builder = old.builder,
                    inventory = old.inventory,
                    sleepinghandsitem = old.sleepinghandsitem,
                    sleepingactiveitem = old.sleepingactiveitem,
                    petleash = old.petleash,
                    mapexplorer = old.mapexplorer,
                }
                local swapped = deepcopy(session)
                swapped.prefab = character
                swapped.metadata = DataDumper({ character = character }, nil, BRANCH ~= "dev")
                swapped.data = DataDumper(record, nil, BRANCH ~= "dev")
                result[i] = swapped
            end
        end
    end
    return found and result or nil
end

local function released_character(run)
    local previous = get_throne_occupant(run)
    return previous and Prefabs[previous.character] and previous.character or "waxwell"
end

function ShardAdventureIndex:PrepareHomeReturn(opts, cb)
    if not opts.home_users then
        cb(true)
        return
    end
    opts.home_exchange = nil
    require("adventurehome").Probe(self:GetState(), opts.home_users, opts.unlocker, function(ok, report, exchange)
        opts.home_exchange = exchange
        cb(ok, report)
    end)
end

function ShardAdventureIndex:RecordHomeReport(shardid, reply)
    self._home_reports = self._home_reports or {}
    self._home_reports[tostring(shardid)] = { id = reply.request_id, users = reply.home_users }
end

local function collect_home_reports(self, request)
    local reports = {}
    if not request and ShardWorldIndex:IsMasterShard() then
        for shardid in pairs(ShardList or {}) do
            if tostring(shardid) ~= tostring(SHARDID.MASTER) and shardid ~= "Master" then
                return nil
            end
        end
    end
    for _, shardid in ipairs(request and request.shardids or {}) do
        local report = self._home_reports and self._home_reports[tostring(shardid)]
        if not report or report.id ~= request.id or type(report.users) ~= "table" then
            return nil
        end
        table.insert(reports, report.users)
    end
    self._home_reports = nil
    return reports
end

function ShardAdventureIndex:ReturnToMainWorld(reason, cb, opts)
    local index = self.index
    local worldindex = index.worldindex
    cb = cb or NOOP

    local run = worldindex:GetState(ADVENTURE_WORLD_INDEX_FILE_ID)
    if run == nil or not run.active or run.main == nil then
        print("[Adventure Mode] No active adventure to return from.")
        cb(false)
        return
    end

    opts = opts or {}
    opts.home_reports = collect_home_reports(self, opts.request)
    opts.request = nil
    if not opts.home_reports then
        cb(false)
        return
    end
    require("adventurehome").Resolve(run, opts, function(sessions, exchange, remote)
        if not sessions then
            cb(false)
            return
        end
        local userid, character, position
        if exchange then
            local ok, record = RunInSandboxSafe(exchange.data)
            if not ok or type(record) ~= "table" or not record.x or not record.z then
                cb(false)
                return
            end
            position = {
                x = record.x, y = record.y, z = record.z, puid = record.puid,
                rx = record.rx, ry = record.ry, rz = record.rz,
            }
            sessions = ShardWorldIndex:MergeSessionLists({ exchange }, sessions)
            userid, character = exchange.userid, opts.released
        end
        if reason == "maxwellthrone" and not run.secondary then
            local replacement = get_maxwell_throne_puppet_record(opts.throne_replacement)
            if not replacement or not replacement.userid then
                cb(false)
                return
            end
            if not remote then
                userid, character = replacement.userid, released_character(run)
            end
            run.throne_replacement = replacement
        end
        if userid then
            sessions = character and exchange_throne_character(sessions, userid, character)
            if not sessions then
                run.throne_replacement = nil
                print("[Adventure Mode] Missing home session for the throne unlocker.")
                cb(false)
                return
            end
        end
        local home = run.home or run.main
        local previous_positions = home.player_positions
        if position then
            home.player_positions = deepcopy(previous_positions or {})
            home.player_positions[exchange.userid] = position
            -- Keep the pre-swap record alongside the suspended world's other originals.
            run.throne_original_session = exchange
        end
        worldindex:ReturnToStoredWorld(reason or "return", function(success)
            if success then
                if opts ~= nil and opts.defer_parent_restore then
                    cb(true)
                    return
                end
                local finished_run = worldindex:GetState(ADVENTURE_WORLD_INDEX_FILE_ID) or run
                worldindex:RestoreParentWorldIndex(finished_run, function(parent_restored)
                    cb(parent_restored == true)
                end)
                return
            end
            run.throne_replacement = nil
            run.throne_original_session = nil
            home.player_positions = previous_positions
            cb(success)
        end, sessions, opts)
    end)
end

function ShardAdventureIndex:Start(opts, cb)
    if type(opts) == "function" and cb == nil then
        cb = opts
        opts = nil
    end
    cb = cb or NOOP
    local index = self.index
    opts = opts or {}
    if self:IsActive() then
        print("[Adventure Mode] Adventure already active.")
        cb(false)
        return false
    end
    local main_session = index:GetSession()
    if main_session == nil or main_session == "" then
        print("[Adventure Mode] Cannot begin adventure without a main world session.")
        cb(false)
        return false
    end
    local forwarded_forest_source = opts.forwarded_source_world_type == "forest" and
        ShardWorldIndex:IsMasterShard()
    if not is_forest_adventure_entry_world() and not forwarded_forest_source then
        print("[Adventure Mode] Adventure Mode can only be started from a forest world.")
        cb(false)
        return false
    end
    if TheShard ~= nil and not ShardWorldIndex:IsMasterShard() then
        return index.worldindex:RequestForwardedTransition("adventure_start",
        {
            level_sequence = deepcopy(opts.level_sequence),
            chapter = opts.chapter,
            sequence_id = opts.sequence_id,
            source_world_type = "forest",
            require_source_exclusive = true,
            source_player_count = get_local_living_player_count(),
        }, cb)
    end
    local level_sequence, sequence_error = normalize_adventure_playlist(opts.level_sequence or self:BuildPlaylist())
    if level_sequence == nil then
        print("[Adventure Mode] Cannot start adventure: " .. tostring(sequence_error) .. ".")
        cb(false)
        return false
    end
    opts.level_sequence = level_sequence

    local initial_chapter = opts.chapter or 1
    if type(initial_chapter) ~= "number" then
        print("[Adventure Mode] Cannot start at chapter " .. tostring(initial_chapter) .. ".")
        cb(false)
        return false
    end
    initial_chapter = math.floor(initial_chapter)
    if initial_chapter < 1 or initial_chapter > #level_sequence then
        print("[Adventure Mode] Cannot start at chapter " .. tostring(initial_chapter) .. ".")
        cb(false)
        return false
    end
    opts.chapter = initial_chapter
    opts.chapter_revision = get_adventure_chapter_revision(opts.chapter_revision, 1)
    opts.run_id = get_adventure_run_id(opts.run_id) or create_adventure_run_id(index)

    return index.worldindex:RunSecondaryWorldIndexTransition({
        secondary_operation = "BeginSecondaryAdventure",
        secondary_data =
        {
            level_sequence = opts.level_sequence,
            chapter = opts.chapter,
            chapter_revision = opts.chapter_revision,
            sequence_id = opts.sequence_id,
            run_id = opts.run_id,
            reason = "begin",
        },
        rpc_namespace = "AdventureMode",
        secondary_shard_wait_timeout = opts.secondary_shard_wait_timeout,
        secondary_shard_wait_poll_interval = opts.secondary_shard_wait_poll_interval,
        force_players_to_master = true,
        force_players_to_master_modname = "AdventureMode",
        force_players_to_master_rpcname = "ForcePlayersToMaster",
    }, function(done)
        self:Begin(opts, done)
    end, function(success)
        if success then
            restart_current_slot_after_shard_rpc(index, { adventure_transition = "begin" })
        end
        cb(success)
    end)
end

function ShardAdventureIndex:AdvanceShard(opts, cb)
    if type(opts) == "function" and cb == nil then
        cb = opts
        opts = nil
    end
    cb = cb or NOOP
    local index = self.index
    if not self:IsActive() or self._advance_pending or self._reset_pending or self._return_pending then
        cb(false)
        return false
    end
    if TheShard ~= nil and not ShardWorldIndex:IsMasterShard() then
        opts = opts or {}
        local run = self:GetState()
        self._advance_pending = true
        return index.worldindex:RequestForwardedTransition("adventure_advance",
        {
            run_id = run.run_id,
            sequence_id = run.sequence_id,
            chapter = opts.chapter,
            current_chapter = run.chapter,
            chapter_revision = get_adventure_chapter_revision(run.chapter_revision, 1),
            player_sessions = deepcopy(opts.player_sessions),
            require_source_exclusive = true,
            source_player_count = get_local_living_player_count(),
        }, function(success)
            if not success then
                self._advance_pending = false
            end
            cb(success == true)
        end)
    end

    opts = opts or {}
    local run = self:EnsureRunID()
    local requested_chapter = math.floor(tonumber(opts.chapter) or ((run.chapter or 1) + 1))
    local requested_revision = get_next_adventure_chapter_revision(run, opts.chapter_revision)
    if requested_chapter <= #run.level_sequence and requested_revision == nil then
        print("[Adventure Mode] Cannot advance with a stale chapter revision.")
        cb(false)
        return false
    end
    opts.chapter = requested_chapter
    opts.chapter_revision = requested_revision
    local operation = requested_chapter > #run.level_sequence and
        "ReturnSecondaryAdventure" or "AdvanceSecondaryAdventure"
    local secondary_opts =
    {
        reason = operation == "ReturnSecondaryAdventure" and "complete" or "advance",
        run_id = run.run_id,
        sequence_id = run.sequence_id,
    }
    if operation ~= "ReturnSecondaryAdventure" then
        secondary_opts.chapter = requested_chapter
        secondary_opts.chapter_revision = requested_revision
    end

    self._advance_pending = true
    local completed = false
    local function finish(success)
        if completed then
            return
        end
        completed = true
        if success ~= true then
            self._advance_pending = false
        end
        cb(success == true)
    end

    return index.worldindex:RunSecondaryWorldIndexTransition({
        secondary_operation = operation,
        secondary_data = function()
            if operation == "ReturnSecondaryAdventure" then
                return require("adventurehome").Request(run, "complete")
            end
            return secondary_opts
        end,
        rpc_namespace = "AdventureMode",
        secondary_shard_wait_timeout = opts.secondary_shard_wait_timeout,
        secondary_shard_wait_poll_interval = opts.secondary_shard_wait_poll_interval,
        save_current = false,
        force_players_to_master = true,
        force_players_to_master_modname = "AdventureMode",
        force_players_to_master_rpcname = "ForcePlayersToMaster",
    }, function(done, request)
        if operation == "ReturnSecondaryAdventure" then
            self:ReturnToMainWorld("complete", done,
            {
                request = request,
                defer_cleanup = true,
                defer_parent_restore = true,
            })
        else
            self:Advance(opts, done)
        end
    end, function(success, phase)
        if success and operation ~= "ReturnSecondaryAdventure" then
            restart_current_slot_after_shard_rpc(index, { adventure_transition = "advance" })
            finish(true)
            return
        end

        if success then
            local finished_run = self:GetState()
            index.worldindex:FinalizeDeferredReturn(finished_run, function(finalized)
                if not finalized then
                    print("[Adventure Mode] Deferred return cleanup will resume after restart.")
                end
                restart_current_slot_after_shard_rpc(index)
                finish(true)
            end)
            return
        end

        if phase == "local" or
            phase == "commit" and operation ~= "ReturnSecondaryAdventure" then
            index.worldindex:RollbackPendingGeneration(function(rolled_back, was_pending)
                if was_pending and not rolled_back then
                    print("[Adventure Mode] Pending chapter rollback will resume after restart.")
                    restart_current_slot_after_shard_rpc(index)
                end
                finish(false)
            end, ADVENTURE_WORLD_INDEX_FILE_ID)
        elseif phase == "commit" then
            index.worldindex:RollbackDeferredReturn(self:GetState(), function()
                finish(false)
            end)
        else
            finish(false)
        end
    end)
end

function ShardAdventureIndex:CompleteShard(opts, cb)
    return self:AdvanceShard(opts, cb)
end

function ShardAdventureIndex:FinishForwardedReset(request_id, success)
    if request_id ~= self._forwarded_reset_request_id then
        return false
    end

    if self._forwarded_reset_timeout_task ~= nil then
        self._forwarded_reset_timeout_task:Cancel()
        self._forwarded_reset_timeout_task = nil
    end
    self._forwarded_reset_request_id = nil

    local callbacks = self._reset_callbacks
    self._reset_callbacks = nil
    if success ~= true then
        self._reset_pending = false
    end
    for _, callback in ipairs(callbacks) do
        callback(success == true)
    end
    return true
end

function ShardAdventureIndex:FinishForwardedReturn(request_id, success)
    if request_id ~= self._forwarded_return_request_id then
        return false
    end

    if self._forwarded_return_timeout_task ~= nil then
        self._forwarded_return_timeout_task:Cancel()
        self._forwarded_return_timeout_task = nil
    end
    self._forwarded_return_request_id = nil

    local callbacks = self._return_callbacks
    self._return_callbacks = nil
    self._return_pending = false
    for _, callback in ipairs(callbacks) do
        callback(success == true)
    end
    return true
end

function ShardAdventureIndex:ResetCurrentChapterShard(opts, cb)
    if type(opts) == "function" and cb == nil then
        cb = opts
        opts = nil
    end
    cb = cb or NOOP
    opts = opts or {}

    local index = self.index

    if self._reset_pending then
        if self._reset_callbacks ~= nil then
            table.insert(self._reset_callbacks, cb)
        else
            cb(true)
        end
        return true
    end

    if not self:IsActive() or self._advance_pending or self._return_pending then
        cb(false)
        return false
    end

    local run = self:EnsureRunID()

    if TheShard ~= nil and not ShardWorldIndex:IsMasterShard() then
        local request_id = create_adventure_reset_request_id()
        self._reset_pending = true
        self._reset_callbacks = { cb }
        self._forwarded_reset_request_id = request_id
        ShardWorldIndex:SendRPCToMasterShard("AdventureMode", "ResetAdventureWorld", {
            request_id = request_id,
            reason = opts.reason or "worldreset",
            run_id = run.run_id,
            sequence_id = run.sequence_id,
            chapter = run.chapter,
            chapter_revision = get_adventure_chapter_revision(run.chapter_revision, 1),
        })
        if TheWorld ~= nil then
            self._forwarded_reset_timeout_task = TheWorld:DoStaticTaskInTime(FORWARDED_RESET_TIMEOUT, function()
                self._forwarded_reset_timeout_task = nil
                self:FinishForwardedReset(request_id, false)
            end)
        else
            self:FinishForwardedReset(request_id, false)
        end
        return true
    end

    local chapter = math.floor(tonumber(run.chapter) or 1)
    local chapter_revision = get_next_adventure_chapter_revision(run, opts.chapter_revision)
    if type(run.level_sequence) ~= "table" or run.level_sequence[chapter] == nil or chapter_revision == nil then
        cb(false)
        return false
    end
    opts.chapter = chapter
    opts.chapter_revision = chapter_revision

    self._reset_pending = true
    self._reset_callbacks = { cb }
    local completed = false
    local function finish(success)
        if completed then
            return
        end
        completed = true

        local callbacks = self._reset_callbacks
        self._reset_callbacks = nil
        if not success then
            self._reset_pending = false
            restart_current_slot_after_shard_rpc(index)
        end
        for _, callback in ipairs(callbacks) do
            callback(success)
        end
    end

    return index.worldindex:RunSecondaryWorldIndexTransition({
        secondary_operation = "ResetSecondaryAdventure",
        secondary_data =
        {
            chapter = chapter,
            chapter_revision = chapter_revision,
            run_id = run.run_id,
            sequence_id = run.sequence_id,
            reason = opts.reason or "worldreset",
        },
        rpc_namespace = "AdventureMode",
        secondary_prepare_timeout = opts.secondary_shard_wait_timeout,
        secondary_shard_wait_timeout = opts.secondary_shard_wait_timeout,
        secondary_shard_wait_poll_interval = opts.secondary_shard_wait_poll_interval,
        force_players_to_master = true,
        force_players_to_master_modname = "AdventureMode",
        force_players_to_master_rpcname = "ForcePlayersToMaster",
        save_current_on_wait_failure = true,
    }, function(done)
        self:ResetCurrentChapter(opts, done)
    end, function(success, phase)
        if success then
            if TheWorld ~= nil then
                TheWorld:PushEvent("ms_worldreset")
            end
            restart_current_slot_after_shard_rpc(index, { adventure_transition = "reset" })
            finish(true)
            return
        end

        if phase == "local" or phase == "commit" then
            index.worldindex:RollbackPendingGeneration(function(rolled_back, was_pending)
                if phase == "local" then
                    if was_pending and not rolled_back then
                        print("[Adventure Mode] Pending chapter reset rollback will resume after restart.")
                    end
                elseif not rolled_back then
                    print("[Adventure Mode] Pending chapter reset rollback will resume after restart.")
                end
                finish(false)
            end, ADVENTURE_WORLD_INDEX_FILE_ID)
        else
            finish(false)
        end
    end)
end

function ShardAdventureIndex:ReturnFromShard(reason, cb, throne_replacement)
    cb = cb or NOOP
    local index = self.index

    if self._return_pending then
        if self._return_callbacks ~= nil then
            table.insert(self._return_callbacks, cb)
        else
            cb(true)
        end
        return true
    end

    if not self:IsActive() or self._advance_pending or self._reset_pending then
        cb(false)
        return false
    end

    local run = self:EnsureRunID()

    if TheShard ~= nil and not ShardWorldIndex:IsMasterShard() then
        local request_id = create_adventure_return_request_id()
        self._return_pending = true
        self._return_callbacks = { cb }
        self._forwarded_return_request_id = request_id
        ShardWorldIndex:SendRPCToMasterShard("AdventureMode", "ReturnFromAdventure", {
            request_id = request_id,
            reason = reason or "return",
            run_id = run.run_id,
            sequence_id = run.sequence_id,
        })
        if TheWorld ~= nil then
            self._forwarded_return_timeout_task = TheWorld:DoStaticTaskInTime(FORWARDED_RETURN_TIMEOUT, function()
                self._forwarded_return_timeout_task = nil
                self:FinishForwardedReturn(request_id, false)
            end)
        else
            self:FinishForwardedReturn(request_id, false)
        end
        return true
    end

    self._return_pending = true
    self._return_callbacks = { cb }
    local completed = false
    local function finish(success)
        if completed then
            return
        end
        completed = true

        local callbacks = self._return_callbacks
        self._return_callbacks = nil
        if not success then
            self._return_pending = false
        end
        for _, callback in ipairs(callbacks) do
            callback(success)
        end
    end

    return index.worldindex:RunSecondaryWorldIndexTransition({
        secondary_operation = "ReturnSecondaryAdventure",
        secondary_data = function()
            return require("adventurehome").Request(run, reason or "return", throne_replacement,
                throne_replacement and released_character(run))
        end,
        rpc_namespace = "AdventureMode",
        force_players_to_master = true,
        force_players_to_master_modname = "AdventureMode",
        force_players_to_master_rpcname = "ForcePlayersToMaster",
    }, function(done, request)
        self:ReturnToMainWorld(reason or "return", done,
        {
            request = request,
            throne_replacement = throne_replacement,
            defer_cleanup = true,
            defer_parent_restore = true,
        })
    end, function(success, phase)
        if success then
            local finished_run = self:GetState()
            index.worldindex:FinalizeDeferredReturn(finished_run, function(finalized)
                if not finalized then
                    print("[Adventure Mode] Deferred return cleanup will resume after restart.")
                end
                restart_current_slot_after_shard_rpc(index)
                finish(true)
            end)
        elseif phase == "commit" then
            index.worldindex:RollbackDeferredReturn(self:GetState(), function()
                finish(false)
            end)
        else
            finish(false)
        end
    end)
end

local function get_secondary_adventure_target(index, opts, operation)
    if operation ~= "BeginSecondaryAdventure" and
        operation ~= "AdvanceSecondaryAdventure" and
        operation ~= "ResetSecondaryAdventure" then
        return nil, ADVENTURE_WORLD_INDEX_FILE_ID
    end

    return
    {
        type = "generated",
        level = build_secondary_adventure_target(),
        world_type = "adventure",
        cleanup_on_return = true,
    },
    ADVENTURE_WORLD_INDEX_FILE_ID
end

local function validate_secondary_adventure(index, opts, active_state, operation)
    if operation == "BeginSecondaryAdventure" then
        local level_sequence, reason = normalize_adventure_playlist(opts.level_sequence)
        local chapter = math.floor(tonumber(opts.chapter) or 0)
        local chapter_revision = math.floor(tonumber(opts.chapter_revision) or 1)
        if level_sequence == nil or chapter < 1 or chapter > #level_sequence or chapter_revision < 1 then
            return false, reason or "invalid chapter"
        end
        opts.level_sequence = level_sequence
        opts.chapter = chapter
        opts.chapter_revision = chapter_revision
        return true
    end
    if active_state == nil or active_state.kind ~= "adventure" then
        return false, "active world index is not an adventure"
    end

    local run_id = type(active_state.run_id) == "string" and active_state.run_id ~= "" and active_state.run_id or nil
    local requested_run_id = type(opts.run_id) == "string" and opts.run_id ~= "" and opts.run_id or nil
    if run_id ~= requested_run_id then
        return false, "adventure run id does not match"
    end
    if (active_state.sequence_id or "default") ~= (opts.sequence_id or "default") then
        return false, "adventure sequence id does not match"
    end

    if operation == "AdvanceSecondaryAdventure" or operation == "ResetSecondaryAdventure" then
        local current_chapter = math.floor(tonumber(active_state.chapter) or 0)
        local requested_chapter = math.floor(tonumber(opts.chapter) or current_chapter)
        local current_revision = math.floor(tonumber(active_state.chapter_revision) or 1)
        local requested_revision = math.floor(tonumber(opts.chapter_revision) or 0)
        if operation == "AdvanceSecondaryAdventure" then
            if requested_chapter <= current_chapter or requested_chapter > #active_state.level_sequence then
                return false, "advance chapter is invalid"
            end
        elseif requested_chapter ~= current_chapter then
            return false, "reset chapter does not match current chapter"
        end
        if requested_revision <= current_revision then
            return false, operation == "AdvanceSecondaryAdventure" and
                "advance chapter revision is stale" or "reset chapter revision is stale"
        end
        opts.chapter = requested_chapter
        opts.chapter_revision = requested_revision
    end

    return true
end

local function register_secondary_adventure_handler(operation, opts)
    ShardWorldIndex:RegisterSecondaryTransitionHandler(operation,
    {
        kind = "adventure",
        is_begin = opts.is_begin == true,
        allows_active_world_index = opts.allows_active_world_index == true,
        needs_target = opts.needs_target ~= false,
        GetTarget = function(index, data)
            return get_secondary_adventure_target(index, data, operation)
        end,
        Validate = function(index, data, active_state)
            return validate_secondary_adventure(index, data, active_state, operation)
        end,
        Dispatch = opts.dispatch,
    })
end

register_secondary_adventure_handler("BeginSecondaryAdventure",
{
    is_begin = true,
    allows_active_world_index = true,
    dispatch = function(index, opts, _, cb)
        index.adventure:BeginSecondary(opts, cb)
    end,
})

register_secondary_adventure_handler("AdvanceSecondaryAdventure",
{
    dispatch = function(index, opts, _, cb)
        index.adventure:AdvanceSecondary(opts, cb)
    end,
})

register_secondary_adventure_handler("ResetSecondaryAdventure",
{
    dispatch = function(index, opts, _, cb)
        index.adventure:ResetCurrentChapterSecondary(opts, cb)
    end,
})

register_secondary_adventure_handler("ReturnSecondaryAdventure",
{
    needs_target = false,
    dispatch = function(index, opts, _, cb)
        index.adventure:ReturnToMainWorld(opts.reason or "return", cb,
        {
            home_exchange = opts.home_exchange,
            released = opts.released,
            defer_cleanup = true,
            defer_parent_restore = true,
        })
    end,
})

ShardWorldIndex:RegisterForwardedTransitionHandler("adventure_start", function(index, opts, cb)
    if opts.source_world_type ~= "forest" or
        not validate_forwarded_source_players(opts) then
        cb(false)
        return
    end
    index.adventure:Start(
    {
        level_sequence = deepcopy(opts.level_sequence),
        chapter = opts.chapter,
        sequence_id = opts.sequence_id,
        forwarded_source_world_type = opts.source_world_type,
    }, cb)
end)

ShardWorldIndex:RegisterForwardedTransitionHandler("adventure_advance", function(index, opts, cb)
    local adventure = index.adventure
    local run = adventure:GetState()
    if not validate_forwarded_source_players(opts) or
        run == nil or run.active ~= true or
        run.run_id ~= opts.run_id or
        (run.sequence_id or "default") ~= (opts.sequence_id or "default") or
        math.floor(tonumber(run.chapter) or 0) ~= math.floor(tonumber(opts.current_chapter) or -1) or
        get_adventure_chapter_revision(run.chapter_revision, 1) ~=
            get_adventure_chapter_revision(opts.chapter_revision, 0) then
        cb(false)
        return
    end

    adventure:AdvanceShard(
    {
        chapter = opts.chapter,
        player_sessions = deepcopy(opts.player_sessions),
    }, cb)
end)
