-- Each shard checks its own suspended world. Only residency flags cross shards.
local Home = {}

local function OriginalSessions(run)
    local home = run.home or run.main
    local sessions = {}
    for _, session in ipairs(home.player_sessions or {}) do
        -- Old returns could have staged a stripped late joiner in run.main.
        if session.mode ~= "character_only" or not (run.late_joiners and run.late_joiners[session.userid]) then
            table.insert(sessions, session)
        end
    end
    local parent = run.parent_world_index_state
    if parent and parent.pending_player_session_id == home.session_id then
        sessions = ShardWorldIndex:MergeSessionLists(sessions, parent.pending_player_sessions)
    end
    return sessions or {}
end

local function Candidates(run)
    local original = ShardWorldIndex:SessionsToUseridMap(OriginalSessions(run))
    local candidates = ShardWorldIndex:SessionListToMap(run.adventure_player_sessions)
    for _, session in ipairs(ShardWorldIndex:CollectPlayerSessions() or {}) do
        candidates[session.userid] = session
    end
    for userid in pairs(original) do
        candidates[userid] = nil
    end
    return candidates
end

function Home.Request(run, reason, replacement, released)
    local users = {}
    for userid in pairs(Candidates(run)) do
        users[userid] = true
    end
    return {
        reason = reason,
        run_id = run.run_id,
        sequence_id = run.sequence_id,
        home_users = users,
        unlocker = replacement and users[replacement.userid] and replacement.userid or nil,
        released = released,
    }
end

-- Never stage a new snapshot for an existing offline user. The only exception
-- is the character swap, which needs the original inventory on its owning shard.
function Home.Probe(run, users, unlocker, cb)
    local home = run and (run.home or run.main)
    if not home or not home.session_id then
        cb(false)
        return
    end
    local known = ShardWorldIndex:SessionListToMap(OriginalSessions(run))
    local result = {}
    local swapfile
    for userid in pairs(users) do
        if known[userid] then
            result[userid] = "home"
        else
            local file = TheNet:GetUserSessionFile(home.session_id, userid)
            if file then
                result[userid] = "home"
                if userid == unlocker then
                    swapfile = file
                end
            elseif (run.participants and run.participants[userid]) or
                (run.home_player_history and run.home_player_history[userid]) or
                (home.player_positions and home.player_positions[userid]) then
                -- This player may now live on another shard. Require a positive
                -- match there before accepting the return.
                result[userid] = "departed"
            else
                result[userid] = "absent"
            end
        end
    end
    if not swapfile then
        cb(true, result, unlocker and users[unlocker] and known[unlocker])
        return
    end

    TheNet:DeserializeUserSession(swapfile, function(success, raw)
        local ok, record = RunInSandboxSafe(success and type(raw) == "string" and raw or "")
        if not ok or type(record) ~= "table" or type(record.prefab) ~= "string"
            or type(record.data) ~= "table" or not record.x or not record.z then
            print("[Adventure Mode] Unable to load the unlocker's home character.")
            cb(false)
            return
        end
        if record.data.migration and record.data.migration.sessionid == home.session_id then
            result[unlocker] = "departed"
            cb(true, result)
            return
        end
        cb(true, result, {
            userid = unlocker, prefab = record.prefab, data = raw, mode = "full",
            metadata = DataDumper({ character = record.prefab }, nil, BRANCH ~= "dev"),
            origin_session_id = home.session_id,
        })
    end)
end

local function ResolveUsers(candidates, localUsers, reports, unlocker)
    local new = {}
    local remoteSwap = false
    for userid, session in pairs(candidates) do
        local resident = localUsers[userid] == "home"
        local departed = localUsers[userid] == "departed"
        for _, report in ipairs(reports) do
            local status = report[userid]
            if status == "home" then
                if userid == unlocker and resident then
                    return nil
                end
                resident = true
                if userid == unlocker then
                    remoteSwap = true
                end
            elseif status == "departed" then
                departed = true
            elseif status ~= "absent" then
                return nil
            end
        end
        if not resident then
            if departed then
                return nil
            end
            table.insert(new, session)
        end
    end
    return new, remoteSwap
end

function Home.Resolve(run, opts, cb)
    local sessions = OriginalSessions(run)
    if run.secondary then
        cb(sessions, opts.home_exchange, false)
        return
    end
    local candidates = Candidates(run)
    local unlocker = opts.throne_replacement and opts.throne_replacement.userid
    Home.Probe(run, candidates, unlocker, function(ok, localUsers, exchange)
        if not ok then
            cb(nil)
            return
        end
        local new, remote = ResolveUsers(candidates, localUsers, opts.home_reports or {}, unlocker)
        if not new then
            print("[Adventure Mode] Incomplete or conflicting home shard records.")
            cb(nil)
            return
        end
        if #new > 0 then
            local stripped = ShardWorldIndex:GetCharacterOnlySessions(new)
            if not stripped or #stripped ~= #new then
                cb(nil)
                return
            end
            sessions = ShardWorldIndex:MergeSessionLists(sessions, stripped)
        end
        cb(sessions, exchange, remote)
    end)
end

return Home
