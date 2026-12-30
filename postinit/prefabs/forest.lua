local AddPrefabPostInit = AddPrefabPostInit
GLOBAL.setfenv(1, GLOBAL)

local function ApplyEndingAmbience(inst)
    if inst._ending_ambience or not inst:IsAdventurePreset("ENDING") then
        return
    end
    inst._ending_ambience = true
    inst.Map:AlwaysDrawWaves(false)
    for _, tile in ipairs({
        WORLD_TILES.ROAD, WORLD_TILES.ROCKY, WORLD_TILES.DIRT, WORLD_TILES.WOODFLOOR,
        WORLD_TILES.GRASS, WORLD_TILES.SAVANNA, WORLD_TILES.FOREST, WORLD_TILES.MARSH,
        WORLD_TILES.IMPASSABLE,
    }) do
        inst:PushEvent("overrideambientsound", { tile = tile, override = "VOID" })
    end
end

-- https://forums.kleientertainment.com/forums/topic/140904-tiles-changes-and-more/
local function tile_physics_init(inst, ...)
    -- PL's ocean collider
    inst.Map:AddTileCollisionSet(
        COLLISION.LAND_OCEAN_LIMITS,
        TileGroups.LandTiles, false,
        TileGroups.LandTiles, true,
        0.25, 128 -- 亚丹: 最后一个参数是在C层切分的碰撞体的大小, 值越小碰撞体重建越快, 但是不重建时的性能越差
    )
    -- standard impassable collider
    inst.Map:AddTileCollisionSet(
        COLLISION.GROUND,
        TileGroups.ImpassableTiles, true,
        TileGroups.ImpassableTiles, false,
        0.25, 128
    )
end

AddPrefabPostInit("forest", function(inst)
    if inst.is_adventure then
        inst.Map:AlwaysDrawWaves(true)
        ApplyEndingAmbience(inst)
        inst:ListenForEvent("adventuresnapshotchanged", ApplyEndingAmbience)
        inst.Map:DoOceanRender(false)
        inst.Map:SetUndergroundFadeHeight(12) -- 看起来效果最好
        
        inst.WaveComponent:SetWaveParams(13.5, 2.5)                     -- wave texture u repeat, forward distance between waves
        inst.WaveComponent:SetWaveSize(80, 3.5)                         -- wave mesh width and height
        inst.WaveComponent:SetWaveTexture("images/wave.tex")
        inst.WaveComponent:SetWaveEffect("shaders/waves.ksh")           -- See source\game\components\WaveRegion.h
        
        if inst.components.ambientsound then
            inst.components.ambientsound:SetWavesEnabled(false)
        end

        inst.tile_physics_init = tile_physics_init
    end

    if not inst.ismastersim then
        return
    end

    if inst.is_adventure then
        inst:AddComponent("ad_frograin")
    end
end)
