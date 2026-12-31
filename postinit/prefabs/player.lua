local AddPlayerPostInit = AddPlayerPostInit
GLOBAL.setfenv(1, GLOBAL)

local TITLE_RETRY_TIME = FRAMES
local TITLE_SEND_RETRY_LIMIT = 30

local function GetAdventureTitleData(run)
    local preset = run ~= nil and run.current_preset or nil
    local chapter = run ~= nil and run.chapter or nil
    local total = run ~= nil and type(run.level_sequence) == "table" and #run.level_sequence or nil
    return preset, chapter, total
end

local function GetAdventurePresentationId(run, preset)
    return table.concat({
        tostring(run.sequence_id or "default"),
        tostring(run.started_at or ""),
        tostring(run.current_session_id or ""),
        tostring(run.chapter or ""),
        tostring(preset),
    }, ":")
end

local function ShowAdventureTitle(inst, retries)
    if not TheWorld.is_adventure or inst.is_snapshot_user_session then
        return
    end

    if inst.userid == nil or inst.userid == "" then
        retries = (retries or 0) + 1
        if retries <= TITLE_SEND_RETRY_LIMIT then
            inst:DoStaticTaskInTime(TITLE_RETRY_TIME, ShowAdventureTitle, retries)
        end
        return
    end

    local run = ShardGameIndex.adventure:GetState()
    local preset, chapter, total = GetAdventureTitleData(run)
    if preset == nil or chapter == nil or total == nil then
        retries = (retries or 0) + 1
        if retries <= TITLE_SEND_RETRY_LIMIT then
            inst:DoStaticTaskInTime(TITLE_RETRY_TIME, ShowAdventureTitle, retries)
        end
        return
    end

    local presentation_id = GetAdventurePresentationId(run, preset)
    if preset == "ENDING" then
        if not inst._ad_ending_arrival then
            return
        end
        presentation_id = presentation_id..":"..tostring(inst.GUID)
    end
    if inst._adventure_title_id == presentation_id then
        return
    end

    local maxwell_intro = TheWorld.components.maxwellintrospawner
    if inst:HasTag("playerghost") or (inst.components.health and inst.components.health:IsDead()) then
        if maxwell_intro then
            maxwell_intro:RemoveParticipant(inst.userid)
        end
        inst._adventure_title_id = presentation_id
        return
    end
    if maxwell_intro and maxwell_intro:IsClosed() then
        if maxwell_intro.phase == "title" or maxwell_intro.phase == "playing" or maxwell_intro.missed[inst.userid] then
            maxwell_intro:WakeLatePlayer(inst)
        end
        inst._adventure_title_id = presentation_id
        return
    end
    local play_maxwell_intro = false
    if preset == "ENDING" then
        if not maxwell_intro or not maxwell_intro:PrepareEnding(inst, presentation_id) then
            return
        end
    elseif maxwell_intro then
        play_maxwell_intro = maxwell_intro:PreparePlayer(inst, presentation_id)
    end
    local wait_for_players = play_maxwell_intro and maxwell_intro:ShouldWaitForPlayers() or false

    SendModRPCToClient(
        GetClientModRPC("AdventureMode", "StartAdventurePresentation"),
        inst.userid,
        presentation_id,
        preset,
        chapter,
        total,
        play_maxwell_intro,
        wait_for_players
    )
    inst._adventure_title_id = presentation_id
end

local function OnLocalPlayerActivated(inst)
    if TheFrontEnd ~= nil then
        TheFrontEnd:OnLocalPlayerActivated(inst)
    end
end

local function OnLocalPlayerDeactivated(inst)
    if TheFrontEnd ~= nil then
        TheFrontEnd:OnLocalPlayerDeactivated(inst)
    end
end

local function RestoreChapterStats(inst)
    local health = inst.components.health
    if health == nil or health:IsDead() or inst:HasTag("playerghost") then
        return
    end
    if inst.components.temperature then
        inst.components.temperature:SetTemperature(30)
    end
    if health:GetPercent() < .2 then
        health:SetPercent(.2, true, "file_load")
    end
    local sanity = inst.components.sanity
    if sanity and sanity:GetRealPercent() < .3 then
        sanity:SetPercent(.3, true)
    end
    local hunger = inst.components.hunger
    if hunger and hunger:GetPercent() < .4 then
        hunger:SetPercent(.4, true)
    end
end

local function OnAdventurePlayerActivated(inst)
    if inst.is_snapshot_user_session then
        return
    end
    ShardGameIndex.adventure:OnPlayerActivated(inst)
end

local function OnAdventurePlayerDeactivated(inst)
    if not inst.is_snapshot_user_session then
        ShardGameIndex.adventure:OnPlayerDeactivated(inst)
    end
end

AddPlayerPostInit(function(inst)
    inst._ad_parts_island = net_bool(inst.GUID, "adventure.parts_island")
    ShardGameIndex.adventure:RememberStartingInventory(inst)

    if TheWorld ~= nil and TheWorld.ismastersim then
        if TheWorld.is_adventure then
            local OnLoad = inst.OnLoad
            function inst:OnLoad(data, newents)
                if OnLoad then
                    OnLoad(self, data, newents)
                end
                if data and data.adventure_chapter_arrival then
                    RestoreChapterStats(self)
                end
            end
        end
        inst:ListenForEvent("playeractivated", OnAdventurePlayerActivated)
        -- Server-side event for both remote players and the listen host.
        inst:ListenForEvent("player_despawn", OnAdventurePlayerDeactivated)
        inst:ListenForEvent("playeractivated", ShowAdventureTitle)
        inst:DoStaticTaskInTime(0, ShowAdventureTitle)
        inst:DoTaskInTime(0, OnAdventurePlayerActivated)
    end

    if TheNet == nil or not TheNet:IsDedicated() then
        inst:ListenForEvent("playeractivated", OnLocalPlayerActivated)
        inst:ListenForEvent("playerdeactivated", OnLocalPlayerDeactivated)
    end
end)
