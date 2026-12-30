local AddPrefabPostInit = AddPrefabPostInit
GLOBAL.setfenv(1, GLOBAL)

AddPrefabPostInit("homesign", function(inst)
    if not TheWorld.ismastersim then
        return
    end

    local topology = TheWorld.topology
    local overrides = topology ~= nil and topology.overrides or nil
    if overrides ~= nil and (overrides.task_set == "HAMLET_SECONDARY" or overrides.task_set == "ADVENTURE_SECONDARY") then
        if inst.components.writeable:GetText() == nil then
            inst.components.writeable:SetText(STRINGS.UI.ADVENTUREMODE_SIGN)
        end
    end
end)
