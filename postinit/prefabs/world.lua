local AddPrefabPostInit = AddPrefabPostInit
GLOBAL.setfenv(1, GLOBAL)

local function OnAdventureSnapshot(inst, snapshot)
    if snapshot and snapshot.preset == "TWOLANDS" and inst.components.adventuremanager == nil then
        inst:AddComponent("adventuremanager")
    end
end

AddPrefabPostInit("world", function(inst)
    inst:ListenForEvent("adventuresnapshotchanged", OnAdventureSnapshot)
    if not TheWorld.ismastersim then
        return
    end

    if inst.components.blockertransversewall == nil then
        inst:AddComponent("blockertransversewall")
    end

    if TheWorld.is_adventure and TheWorld.ismastershard and inst.components.maxwellintrospawner == nil then
        inst:AddComponent("maxwellintrospawner")
    end
end)
