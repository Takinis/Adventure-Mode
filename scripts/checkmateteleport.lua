local SOUND = "dontstarve/common/teleportato/"

local function Reset(inst, removing)
    local player = inst.traveller
    inst.traveller = nil
    if inst.task then
        inst.task:Cancel()
        inst.task = nil
    end
    if player and player:IsValid() then
        inst:RemoveEventCallback("onremove", inst.ontravellerremoved, player)
        if inst.fading then
            player:ScreenFade(true, 3)
        end
        if inst.pulling then
            player:SetCameraDistance()
            if player.sg.currentstate.name == "teleportato_teleport" then
                player.sg:GoToState(inst.arrived and "wakeup" or "idle")
            end
        end
    end
    inst.pulling, inst.fading, inst.arrived = nil, nil, nil
    inst.SoundEmitter:KillSound("active")
    if removing then
        return
    end
    if inst.components.teleportatoassembly then
        inst.AnimState:PlayAnimation("idle_on", true)
        inst.SoundEmitter:PlaySound(SOUND.."teleportato_idle_LP", "teleportato_idle")
    else
        inst.AnimState:PlayAnimation("idle_off", true)
    end
    inst.components.activatable.inactive = true
end

local function GetTraveller(inst)
    local player = inst.traveller
    local throne = TheSim:FindFirstEntityWithTag("maxwellthrone")
    if not player or not player:IsValid() or player:HasTag("playerghost") or
        player.components.health:IsDead() or not throne or throne._endgame_started or
        (inst.pulling and player.sg.currentstate.name ~= "teleportato_teleport") then
        Reset(inst)
        return
    end
    return player, throne
end

local function Teleport(inst)
    local player, throne = GetTraveller(inst)
    if not player then
        return
    end
    local destination = TheSim:FindFirstEntityWithTag("teleportlocation")
    if not destination then
        return Reset(inst)
    end
    player.Physics:Teleport(destination.Transform:GetWorldPosition())
    inst.arrived = true
    inst.task = inst:DoTaskInTime(3, Reset)
    if throne.puppet and throne.puppet:IsValid() and throne.puppet.telefail then
        throne.puppet:telefail()
    end
end

local function Laugh(inst)
    local player = GetTraveller(inst)
    if not player then
        return
    end
    inst.AnimState:PlayAnimation("laugh")
    inst.AnimState:PushAnimation("active_idle", true)
    inst.SoundEmitter:PlaySound(SOUND.."teleportato_maxwelllaugh")
    inst.fading = true
    player:ScreenFade(false, 3)
    inst.task = inst:DoTaskInTime(3, Teleport)
end

local function Pull(inst)
    local player = GetTraveller(inst)
    if not player then
        return
    end
    if not player:IsNear(inst, 5) or player.sg:HasStateTag("busy") then
        return Reset(inst)
    end
    inst.pulling = true
    player.sg:GoToState("teleportato_teleport")
    inst.task = inst:DoTaskInTime(110 * FRAMES, Laugh)
end

local function OpenMouth(inst)
    inst.SoundEmitter:PlaySound(SOUND.."teleportato_activatemouth")
    inst.task = inst:DoTaskInTime(2 - 40 * FRAMES, Pull)
end

local function Activate(inst, player)
    if inst.traveller then
        return false
    end
    if not player or not player:IsValid() or not player.userid or player:HasTag("playerghost") or
        not TheSim:FindFirstEntityWithTag("teleportlocation") then
        inst.components.activatable.inactive = true
        return false
    end
    local assembly = inst.components.teleportatoassembly
    if assembly then
        if not assembly.powered or not assembly:IsComplete() then
            return false
        end
        -- Allow owners to retrieve items stored by older versions.
        local store = inst.components.teleportatostore
        if store:GetSlotRecords(player.userid) then
            inst.components.activatable.inactive = true
            return store:Open(player)
        end
        inst.SoundEmitter:KillSound("teleportato_idle")
        inst.SoundEmitter:KillSound("teleportato_active_idle")
    end
    inst.traveller = player
    inst:ListenForEvent("onremove", inst.ontravellerremoved, player)
    inst.AnimState:PlayAnimation("activate")
    inst.AnimState:PushAnimation("active_idle", true)
    inst.SoundEmitter:PlaySound(SOUND.."teleportato_activate")
    inst.SoundEmitter:PlaySound(SOUND.."teleportato_activeidle_LP", "active")
    inst.task = inst:DoTaskInTime(40 * FRAMES, OpenMouth)
    return true
end

return function(inst)
    inst.components.activatable.OnActivate = Activate
    inst.ontravellerremoved = function()
        inst.traveller = nil
        Reset(inst)
    end
    inst:ListenForEvent("onremove", function()
        if inst.traveller then
            Reset(inst, true)
        end
    end)
end
