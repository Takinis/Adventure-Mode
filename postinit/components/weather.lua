local AddComponentPostInit = AddComponentPostInit
GLOBAL.setfenv(1, GLOBAL)

-- Reign of Giants uses a separate threshold for rain turning into snow.
local RAIN_TO_SNOW = { autumn = -8, winter = 2 }
local INITIAL_SNOW = { autumn = -5, winter = 5 }

local function ConfigurePrecipitation(self, inst)
    local update = self.OnUpdate
    local tick = inst:GetAdventureEventCallback("seasontick", TheWorld, "scripts/components/weather.lua")
    local rates = tick and ToolUtil.GetUpvalue(tick, "MOISTURE_RATES")
    local thresholds = tick and ToolUtil.GetUpvalue(tick, "START_SNOW_THRESHOLDS")
    local moisture = ToolUtil.GetUpvalue(update, "_moisture")
    local ceiling = ToolUtil.GetUpvalue(update, "_moistureceil")
    local start = ToolUtil.GetUpvalue(update, "StartPrecipitation")
    local stop = ToolUtil.GetUpvalue(update, "StopPrecipitation")
    if not (rates and thresholds and moisture and ceiling and start and stop
        and ToolUtil.GetUpvalue(stop, "RandomizeMoistureCeil")
        and ToolUtil.GetUpvalue(start, "RandomizePeakPrecipitationRate")) then
        print("[Adventure Mode] Could not configure adventure precipitation")
        return
    end

    -- The level preset supplies the moisture multiplier.
    rates.MIN.winter = 1
    for season, threshold in pairs(RAIN_TO_SNOW) do
        thresholds[season] = threshold
    end
    ToolUtil.SetUpvalue(update, "_startsnowthreshold", RAIN_TO_SNOW.autumn)
    ToolUtil.SetUpvalue(update, "StartPrecipitation", function(temperature)
        local season = TheWorld.state.season
        if INITIAL_SNOW[season] then
            -- DST compares both initial and ongoing precipitation to the same threshold.
            temperature = temperature + RAIN_TO_SNOW[season] - INITIAL_SNOW[season]
        end
        start(temperature)
    end)

    ToolUtil.SetUpvalue(start, "RandomizePeakPrecipitationRate", function(season)
        return math.random(10, season == "winter" and 80 or 66) / 100
    end)

    -- The first ceiling is independent of season. OnLoad restores saved storms.
    ceiling:set((1 + math.random() * 3) * TUNING.TOTAL_DAY_TIME)
    ToolUtil.SetUpvalue(stop, "RandomizeMoistureCeil", function()
        local days = 1 + math.random() * 3
        if TheWorld.state.season ~= "winter" then
            days = days * 2
        end
        return math.max(days * TUNING.TOTAL_DAY_TIME, moisture:value() * 1.2)
    end)

    local OnLoad = self.OnLoad
    function self:OnLoad(data)
        OnLoad(self, data)
        local threshold = RAIN_TO_SNOW[data.season or "autumn"]
        if threshold then
            ToolUtil.SetUpvalue(update, "_startsnowthreshold", threshold)
        end
    end
end

AddComponentPostInit("weather", function(self, inst)
    if not TheWorld:IsAdventurePreset("RAINY") and not TheWorld:IsAdventurePreset("TWOLANDS") then
        return
    end
    if TheWorld.ismastersim then
        ConfigurePrecipitation(self, inst)
    end

    local OnUpdate = self.OnUpdate
    local rainfx = ToolUtil.GetUpvalue(OnUpdate, "_rainfx")
    local peak = ToolUtil.GetUpvalue(OnUpdate, "CalculatePrecipitationRate._peakprecipitationrate")
    if not rainfx or not peak then
        return
    end

    function self:OnUpdate(dt)
        OnUpdate(self, dt)
        if rainfx.particles_per_tick > 0 then
            local rate = rainfx.particles_per_tick / 5
            local intensity = peak:value() * rate
            rainfx.particles_per_tick = 5 * rate + 25 * intensity
            rainfx.splashes_per_tick = 1 + 2 * intensity
        end
    end
    if self.LongUpdate == OnUpdate then
        self.LongUpdate = self.OnUpdate
    end
end)
