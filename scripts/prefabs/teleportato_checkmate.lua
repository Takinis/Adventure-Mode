local assets = {
    Asset("ANIM", "anim/teleportato.zip"),
    Asset("ANIM", "anim/teleportato_adventure_build.zip"),
}

local function fn()
    local inst = CreateEntity()
    inst.entity:AddTransform()
    inst.entity:AddAnimState()
    inst.entity:AddSoundEmitter()
    inst.entity:AddMiniMapEntity()
    inst.entity:AddNetwork()
    MakeObstaclePhysics(inst, 1.1)
    inst:AddTag("teleportato")
    inst:SetPrefabNameOverride("teleportato_base")
    inst.MiniMapEntity:SetIcon("teleportato.png")
    inst.AnimState:SetBank("teleporter")
    inst.AnimState:SetBuild("teleportato_adventure_build")
    inst.AnimState:PlayAnimation("idle_off", true)
    inst.entity:SetPristine()
    if not TheWorld.ismastersim then
        return inst
    end
    inst:AddComponent("inspectable")
    inst.components.inspectable.getstatus = function() return "ACTIVE" end
    inst:AddComponent("activatable")
    inst.components.activatable.quickaction = true
    require("checkmateteleport")(inst)
    return inst
end

local function marker()
    local inst = CreateEntity()
    inst.entity:AddTransform()
    inst:AddTag("CLASSIFIED")
    inst:AddTag("teleportlocation")
    return inst
end

return Prefab("teleportato_checkmate", fn, assets),
    Prefab("teleportlocation", marker)
