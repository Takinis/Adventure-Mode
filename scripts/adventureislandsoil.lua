-- Farming_Manager uses global wetness both as a lower bound and as a fallback
-- for empty tiles. Keep its grids and save format, but choose the bound per tile.
return function(manager, farm)
    local world = manager.inst
    local refresh = farm._RefreshSoilMoisture
    local set, scope, slot = ToolUtil.GetUpvalue(refresh, "SetSoilMoisture")
    local soil = set and ToolUtil.GetUpvalue(set, "_moisturegrid")
    local drinkers = set and ToolUtil.GetUpvalue(set, "_drinkersgrid")
    local overlays = set and ToolUtil.GetUpvalue(set, "_overlaygrid")
    if not (soil and drinkers and overlays) then
        print("[Adventure Mode] Regional soil moisture unavailable")
        return
    end

    local function TileCenter(index)
        return world.Map:GetTileCenterPoint(soil:GetXYFromIndex(index))
    end

    local function SetMoisture(index, value)
        if manager:IsPartsAtPoint(TileCenter(index)) ~= false then
            return set(index, value)
        end
        local before = soil:GetDataAtIndex(index)
        -- New farmland on the dry island starts dry even during a storm.
        local amount = before == nil and 0 or Clamp(value, 0, TUNING.SOIL_MAX_MOISTURE_VALUE)
        if before == amount then
            return
        end
        soil:SetDataAtIndex(index, amount)
        local overlay = overlays:GetDataAtIndex(index)
        if overlay then
            overlay:UpdateMoisture(amount / TUNING.SOIL_MAX_MOISTURE_VALUE)
        end
        local plants = drinkers:GetDataAtIndex(index)
        local wasMoist = (before or 0) > 0
        local isMoist = amount > 0
        if plants and wasMoist ~= isMoist then
            for plant in pairs(plants) do
                plant.components.farmsoildrinker:OnSoilMoistureStateChange(isMoist, wasMoist)
                plant:AddOrRemoveTag("wildfireprotected", isMoist)
            end
        end
    end

    -- This setter is shared by watering cans, tile creation and the periodic update.
    debug.setupvalue(scope, slot, SetMoisture)
    local isMoist = farm.IsSoilMoistAtPoint
    function farm:IsSoilMoistAtPoint(x, y, z)
        if manager:IsPartsAtPoint(x, y, z) == false then
            return (soil:GetDataAtPoint(world.Map:GetTileCoordsAtPoint(x, y, z)) or 0) > 0
        end
        return isMoist(self, x, y, z)
    end

    function farm:_RefreshSoilMoisture(dt)
        local state = world.state
        if not state.israining and state.wetness == 0 then
            return refresh(self, dt)
        end
        for index, amount in pairs(soil.grid) do
            local x, y, z = TileCenter(index)
            local exposed = manager:IsPartsAtPoint(x, y, z) ~= false
            if exposed and amount < state.wetness then
                set(index, state.wetness)
            else
                local rain = exposed and state.israining and state.precipitationrate or 0
                local rate = rain * TUNING.SOIL_RAIN_MOD
                if rain <= 0 then
                    local low, high = TUNING.SOIL_MIN_DRYING_TEMP, TUNING.SOIL_MAX_DRYING_TEMP
                    rate = Remap(Clamp(GetTemperatureAtXZ(x, z), low, high), low, high,
                        TUNING.SOIL_MIN_TEMP_DRY_RATE, TUNING.SOIL_MAX_TEMP_DRY_RATE)
                end
                local plants = drinkers:GetDataAtIndex(index)
                if plants then
                    for plant in pairs(plants) do
                        rate = rate + plant.components.farmsoildrinker:GetMoistureRate()
                    end
                end
                SetMoisture(index, amount + dt * rate)
            end
        end
    end

    return function()
        debug.setupvalue(scope, slot, set)
        farm._RefreshSoilMoisture = refresh
        farm.IsSoilMoistAtPoint = isMoist
    end
end
