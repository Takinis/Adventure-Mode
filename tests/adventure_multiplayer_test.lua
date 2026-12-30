-- Run with Lua 5.1 from the Adventure-Mode directory.
local scripts = os.getenv("DST_SCRIPTS") or "../../data/databundles/scripts"
dofile(scripts.."/class.lua")
dofile(scripts.."/dumper.lua")
package.path = "scripts/?.lua;"..package.path

local function Noop() end
local function Yes() return true end
local function No() return false end

local function Session(id, character, item)
    return {
        userid = id,
        prefab = character,
        data = DataDumper({ prefab = character, x = 7, z = 9, data = { inventory = { item = item } } }),
    }
end

function RunInSandboxSafe(raw)
    local fn = loadstring(raw)
    if not fn then return false end
    return pcall(fn)
end

local files = {}
TheNet = {}
function TheNet:GetUserSessionFile(id, user)
    if files[id] and files[id][user] then return files[id][user] end
end
function TheNet:DeserializeUserSession(file, cb)
    cb(file ~= "bad", file)
end

ShardWorldIndex = {}
function ShardWorldIndex:CollectPlayerSessions() return {} end
function ShardWorldIndex:SessionListToMap(sessions)
    local result = {}
    for _, session in ipairs(sessions or {}) do
        result[session.userid] = session
    end
    return result
end
ShardWorldIndex.SessionsToUseridMap = ShardWorldIndex.SessionListToMap
function ShardWorldIndex:GetCharacterOnlySessions(sessions)
    local result = {}
    for _, session in ipairs(sessions) do
        table.insert(result, Session(session.userid, session.prefab))
    end
    return result
end
function ShardWorldIndex:MergeSessionLists(primary, fallback)
    local result = {}
    for _, session in ipairs(primary) do table.insert(result, session) end
    for _, session in ipairs(fallback) do table.insert(result, session) end
    return result
end

local home = require("adventurehome")
local master = {
    main = { session_id = "surface", player_sessions = {
        Session("A", "wilson", "flint"), Session("B", "willow", "rocks"),
    } },
    adventure_player_sessions = { Session("C", "wendy", "nitre") },
}
local caves = { secondary = true, main = { session_id = "cave" } }
local original = Session("C", "wolfgang", "goldnugget")
local function CheckReturn(surface, cave, unlocker, expected)
    files = { surface = { C = surface }, cave = { C = cave } }
    local replacement = { userid = unlocker }
    local request = home.Request(master, "maxwellthrone", replacement, "waxwell")
    local completed = false
    home.Probe(caves, request.home_users, request.unlocker, function(ok, report, caveExchange)
        assert(ok)
        home.Resolve(master, { throne_replacement = replacement, home_reports = { report } },
            function(sessions, exchange, remote)
                completed = true
                if expected == "reject" then
                    assert(sessions == nil)
                    return
                end
                assert(sessions[1] == master.main.player_sessions[1])
                assert(sessions[2] == master.main.player_sessions[2])
                if expected == "new" then
                    assert(#sessions == 3 and sessions[3].prefab == "wendy")
                    local parsed, record = RunInSandboxSafe(sessions[3].data)
                    assert(parsed and not record.data.inventory.item)
                else
                    -- Existing offline users keep the native home file.
                    assert(#sessions == 2)
                end
                assert(remote == (expected == "cave"))
                if expected == "cave" then
                    assert(caveExchange.data == original.data and not exchange)
                elseif expected == "surface" then
                    assert(exchange.data == original.data and not caveExchange)
                end
            end)
    end)
    assert(completed)
end

CheckReturn(original.data, nil, "A", "native")
CheckReturn(nil, original.data, "A", "native")
CheckReturn(nil, nil, "A", "new")
CheckReturn(original.data, nil, "C", "surface")
CheckReturn(nil, original.data, "C", "cave")
CheckReturn(original.data, original.data, "C", "reject")
CheckReturn("bad", nil, "C", "reject")
local migrated = DataDumper({ prefab = "wolfgang", x = 1, z = 2, data = { migration = { sessionid = "surface" } } })
CheckReturn(migrated, original.data, "C", "cave")
CheckReturn(migrated, nil, "C", "reject")
master.home_player_history = { C = true }
CheckReturn(nil, nil, "A", "reject")
CheckReturn(nil, original.data, "C", "cave")

local Spawn = require("adventurespawn")
local correct = { x = 24, z = 30 }
local ending = {
    spawnpoint_master = { { x = 520, z = 440 }, correct },
    diviningrodstart = { { x = 25, z = 30 } },
}
Spawn.RepairEnding(ending)
assert(#ending.spawnpoint_master == 1 and ending.spawnpoint_master[1] == correct)

local function Player(id)
    return {
        userid = id, prefab = "wilson", HasTag = No, IsValid = Yes,
        components = { health = { IsDead = No } },
        DisableLoadingProtection = Noop, DoTaskInTime = Noop,
    }
end
local a, b = Player("A"), Player("B")
AllPlayers = { a }
TheWorld = {
    ismastersim = true, ListenForEvent = Noop, StartWallUpdatingComponent = Noop,
    DoStaticTaskInTime = function(_, delay, fn, owner)
        return { delay = delay, Cancel = Noop, fire = function() fn(TheWorld, owner) end }
    end,
}
ShardGameIndex = { adventure = {
    IsCurrentMaxwellIntroPlayed = No,
    GetState = function() return { chapter = 2, current_preset = "HUB", chapter_arrivals = { A = true, B = true } } end,
} }
GetPlayerClientTable = function() return AllPlayers end
SendModRPCToClient = Noop
GetClientModRPC = Noop
local Intro = require("components/maxwellintrospawner")
local intro = Intro(TheWorld)
assert(intro:PreparePlayer(a, "test") and intro:SetPlayerReady(a, "test"))
intro.grace_task.fire()
assert(intro.phase == "collecting")
intro.timeout_task.fire()
assert(intro.phase == "title" and intro.participants.A == a and intro.missed.B)
assert(not intro:PreparePlayer(b, "test"))

intro = Intro(TheWorld)
assert(intro:PreparePlayer(a, "test") and intro:PreparePlayer(b, "test"))
intro:RemoveParticipant("B")
intro:OnClientAuthenticated("B")
local rejoined = Player("B")
assert(intro:PreparePlayer(rejoined, "test"))
assert(not intro:SetPlayerReady(b, "test"))
assert(intro:SetPlayerReady(a, "test") and intro:SetPlayerReady(rejoined, "test"))
assert(intro.phase == "collecting")
intro.grace_task.fire()
assert(intro.phase == "title" and intro.participants.B == rejoined)
intro:SetTitleFinished(a, "test")
intro.StartSharedIntro = function(self) self.phase = "playing" end
intro.timeout_task.fire()
assert(intro.phase == "playing" and not intro.participants.B and rejoined._ad_wakeup_scheduled)

local ghost = Player("ghost")
ghost.HasTag = Yes
assert(not Intro(TheWorld):PreparePlayer(ghost, "test"))
local Travel = require("components/teleportatotravel")
local travel = Travel({ IsValid = Yes, ListenForEvent = Noop, RemoveEventCallback = Noop, DoTaskInTime = Yes })
travel.confirmedplayers.A = true
local roster = { A = a }
assert(travel:CanAdvance(roster))
AllPlayers = { a, b }
assert(not travel:CanAdvance(roster))
AllPlayers = { a }
travel.onplayerleft(TheWorld, b)
assert(travel.progresschecktask)
print("adventure_multiplayer_test: ok")
