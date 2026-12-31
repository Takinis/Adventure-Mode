-- Only redirect presentation callbacks. World simulation and the network clock
-- must never depend on the island occupied by a listen server's local player.
local function TakeListener(self, event, component)
    local world = self.world
    local path = "components/"..component..".lua"
    local fn = world:GetAdventureEventCallback(event, world, nil, function(callback)
        return debug.getinfo(callback, "S").source:find(path, 1, true)
    end)
    if fn then
        world:RemoveEventCallback(event, fn)
        table.insert(self.restore, function() world:ListenForEvent(event, fn) end)
    end
    return fn
end

local function BindLighting(self)
    local world = self.world
    local phase = world:GetAdventureEventCallback("phasechanged", world, nil, function(callback)
        return debug.getinfo(callback, "S").source:find("components/ambientlighting.lua", 1, true)
    end)
    local target = phase and ToolUtil.GetUpvalue(phase, "ComputeTargetColour")
    local visual = phase and ToolUtil.GetUpvalue(phase, "_overridecolour")
    local push = phase and ToolUtil.GetUpvalue(phase, "PushCurrentColour")
    if not target or not visual or not push then
        return
    end

    -- Native lighting stores separate simulation and visual colours.
    self.visual = visual
    self.setVisualPhase = function(value)
        local previous, fn, index = ToolUtil.GetUpvalue(target, "_phase")
        if not previous or previous == value then
            return target(visual)
        end
        debug.setupvalue(fn, index, value)
        local ok, err = pcall(target, visual)
        debug.setupvalue(fn, index, previous)
        if not ok then
            error(err)
        end
    end
    local weather = TakeListener(self, "weathertick", "ambientlighting")
    if weather then
        local function OnWeatherTick(src, data)
            weather(src, data)
            if not self.parts and visual.lightpercent ~= 1 then
                visual.lightpercent = 1
                push()
            end
        end
        world:ListenForEvent("weathertick", OnWeatherTick)
        table.insert(self.restore, function() world:RemoveEventCallback("weathertick", OnWeatherTick) end)
    end
end

local function BindRain(self)
    local weather = self.world.net.components.weather
    local update = weather.OnUpdate
    local fx = ToolUtil.GetUpvalue(update, "_rainfx")
    if not fx then
        return
    end

    for _, name in ipairs({ "AmbientRainSound", "TreeRainSound", "UmbrellaRainSound", "BarrierSound" }) do
        local start, fn, index = ToolUtil.GetUpvalue(update, "Start"..name)
        local stop = ToolUtil.GetUpvalue(update, "Stop"..name)
        if start and stop then
            debug.setupvalue(fn, index, function(...)
                if self.parts then
                    return start(...)
                end
                stop()
            end)
            table.insert(self.restore, function() debug.setupvalue(fn, index, start) end)
        end
    end

    local function RegionalUpdate(component, dt)
        update(component, dt)
        if not self.parts then
            fx.particles_per_tick = 0
            fx.splashes_per_tick = 0
            self.world.Map:SetOverlayLerp(0)
        end
    end
    weather.OnUpdate = RegionalUpdate
    if weather.LongUpdate == update then
        weather.LongUpdate = RegionalUpdate
    end
    table.insert(self.restore, function()
        if weather.OnUpdate == RegionalUpdate then weather.OnUpdate = update end
        if weather.LongUpdate == RegionalUpdate then weather.LongUpdate = update end
    end)
end

local Presentation = Class(function(self, manager)
    local world = manager.inst
    self.manager = manager
    self.world = world
    self.restore = {}
    self.colour = TakeListener(self, "phasechanged", "colourcube")
    self.rain = TakeListener(self, "precipitationchanged", "ambientsound")
    self.audio = world.components.worldstate:GetWorldStateWatchFn("phase", world, nil, "components/ambientsound.lua")
    if self.audio then
        world:StopWatchingWorldState("phase", self.audio)
        table.insert(self.restore, function() world:WatchWorldState("phase", self.audio) end)
    end
    BindLighting(self)
    BindRain(self)
    self:Update(world.state.time)
end)

function Presentation:Update(time)
    local parts = self.manager:IsOnPartsIsland(ThePlayer)
    local _, phase = self.manager:GetClock(ThePlayer, time)
    local precipitation = parts and self.world.state.precipitation or "none"
    if self.rain and precipitation ~= self.precipitation then
        self.rain(self.world, precipitation)
    end
    if phase ~= self.phase then
        if self.colour then self.colour(self.world, phase) end
        if self.audio then self.audio(self.world, phase) end
    end
    -- A native phase change can occur while the local island is already at dusk.
    if self.visual and (phase ~= self.phase or self.world.state.phase ~= self.basephase
        or self.colours ~= self.visual.currentcolourset) then
        self.setVisualPhase(phase)
        self.colours = self.visual.currentcolourset
    end
    self.parts = parts
    self.precipitation = precipitation
    self.phase = phase
    self.basephase = self.world.state.phase
end

function Presentation:OnRemove()
    for _, restore in ipairs(self.restore) do
        restore()
    end
end

return Presentation
