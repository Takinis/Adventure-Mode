local function IsValidUserId(userid)
	return userid ~= nil and userid ~= ""
end

local function IsLivingPlayer(player)
	return player:IsValid() and not player.is_snapshot_user_session and IsValidUserId(player.userid)
        and player.components.health ~= nil and not player.components.health:IsDead() and
		not player:HasTag("playerghost")
end

local function RecoverPlayerFromTransition(player)
	if player == nil or not player:IsValid() or not player.is_teleporting then
		return
	end

	player.is_teleporting = nil
	if player.sg.currentstate ~= nil and
		player.sg.currentstate.name == "teleportato_teleport" then
		player.sg:GoToState("idle")
	end
	player:SetCameraDistance()
end

local function RunProgressCheck(inst, self)
	self.progresschecktask = nil
	self:Transition()
end

local function PlayLaugh(inst, self)
	self.laughtask = nil
	inst.AnimState:PlayAnimation("laugh", false)
	inst.AnimState:PushAnimation("active_idle", true)
	inst.SoundEmitter:PlaySound("dontstarve/common/teleportato/teleportato_maxwelllaugh", "teleportato_laugh")
end

local function AdvanceShard(world, self, roster)
	self.advancetask = nil
	local function OnResult(success)
		if success then
			return
		end
		self.activating = false
		self.confirmedplayers = {}
		if self.inst:IsValid() then
			self.inst.components.activatable.inactive = true
			self.inst.AnimState:PlayAnimation("idle_on", true)
		end
		for _, player in ipairs(AllPlayers) do
			RecoverPlayerFromTransition(player)
			self:Deny(player, "TELEPORTATO_TRANSITION_FAILED")
		end
	end
	if world:GetSecondaryShardPlayerCount() > 0 or not self:CanAdvance(roster) then
		OnResult(false)
		return
	end
	ShardGameIndex.adventure:AdvanceShard({ travel = self, roster = roster }, OnResult)
end

local TeleportatoTravel = Class(function(self, inst)
	self.inst = inst
	self.activating = false
	self.confirmedplayers = {}
	self.playerdeathcallbacks = {}
	self.progresschecktask = nil
	self.laughtask = nil
	self.advancetask = nil
	self.onplayerspawned = function(_, player)
		self:TrackPlayer(player)
	end
	self.onsecondaryplayerschanged = function()
		self:ScheduleProgressCheck()
	end
	self.onplayerleft = function(_, player)
		self:StopTrackingPlayer(player)
		if IsValidUserId(player.userid) then
			self.confirmedplayers[player.userid] = nil
		end
		if not self.activating and next(self.confirmedplayers) then
			self:ScheduleProgressCheck()
		end
	end

	inst:ListenForEvent("ms_playerspawn", self.onplayerspawned, TheWorld)
	inst:ListenForEvent("master_secondaryplayerschanged", self.onsecondaryplayerschanged, TheWorld)
	inst:ListenForEvent("ms_playerleft", self.onplayerleft, TheWorld)
	for _, player in ipairs(AllPlayers) do
		self:TrackPlayer(player)
	end
end)

function TeleportatoTravel:Deny(doer, reason, ...)
	if doer ~= nil and IsValidUserId(doer.userid) then
		SendModRPCToClient(GetClientModRPC("AdventureMode", "TeleportatoDenied"), doer.userid, reason, ...)
	end
end

function TeleportatoTravel:GetActivationProgress()
	local confirmed = {}
	local confirmedcount = 0
	local playercount = 0
	for _, player in ipairs(AllPlayers) do
		if IsLivingPlayer(player) then
			playercount = playercount + 1
			if self.confirmedplayers[player.userid] then
				confirmed[player.userid] = true
				confirmedcount = confirmedcount + 1
			end
		end
	end
	self.confirmedplayers = confirmed
	return confirmedcount, playercount
end

-- Recheck after the animation and again once the shard roster is locked.
function TeleportatoTravel:CanAdvance(roster)
	local living = 0
	for _, player in ipairs(AllPlayers) do
		if roster[player.userid] ~= player then
			return false
		end
		if IsLivingPlayer(player) then
			if not self.confirmedplayers[player.userid] then
				return false
			end
			living = living + 1
		end
	end
	return living > 0 and self.inst:IsValid()
end

function TeleportatoTravel:Transition(doer)
	if not TheWorld.is_adventure then
		self:Deny(doer, "TELEPORTATO_ADVENTURE_INACTIVE")
		return false
	end
	if not self.inst.components.teleportatoassembly:IsComplete() then
		self:Deny(doer, "TELEPORTATO_INCOMPLETE")
		return false
	end
	if self.activating then
		return false
	end
	if ShardWorldIndex:IsMasterShard() and TheWorld:GetSecondaryShardPlayerCount() > 0 then
		self:Deny(doer, "TELEPORTATO_CAVES")
		return false
	end

	local confirmedcount, playercount = self:GetActivationProgress()
	if playercount == 0 or confirmedcount < playercount then
		self:Deny(doer, "TELEPORTATO_WAITING", confirmedcount, playercount)
		return false
	end

	local store = self.inst.components.teleportatostore
	local roster = {}
	for _, player in ipairs(AllPlayers) do
		if not IsValidUserId(player.userid) or player.is_snapshot_user_session or roster[player.userid] then
			return false
		end
		roster[player.userid] = player
	end

	store:CloseAll()
	self.activating = true
	self.inst.components.activatable.inactive = false
	for _, player in ipairs(AllPlayers) do
		if IsLivingPlayer(player) then
			player.is_teleporting = true
			player.sg:GoToState("teleportato_teleport")
		end
	end

	self.laughtask = self.inst:DoTaskInTime(110 * FRAMES, PlayLaugh, self)
	self.advancetask = TheWorld:DoTaskInTime(5, AdvanceShard, self, roster)
	return true
end

function TeleportatoTravel:SetPlayerActivation(doer, active)
	if not active then
		self.confirmedplayers[doer.userid] = nil
		return false
	end
	if not IsLivingPlayer(doer) then
		return false
	end
	if not TheWorld.is_adventure then
		self:Deny(doer, "TELEPORTATO_ADVENTURE_INACTIVE")
		return false
	end
	if not self.inst.components.teleportatoassembly:IsComplete() then
		self:Deny(doer, "TELEPORTATO_INCOMPLETE")
		return false
	end
	if self.activating then
		return false
	end

	local wasconfirmed = self.confirmedplayers[doer.userid] == true
	self.confirmedplayers[doer.userid] = true
	if not wasconfirmed then
		local confirmedcount, playercount = self:GetActivationProgress()
		SendModRPCToClient(
			GetClientModRPC("AdventureMode", "TeleportatoConfirmed"),
			nil,
			doer:GetDisplayName(),
			confirmedcount,
			playercount
		)
	end
	return self:Transition(doer)
end

function TeleportatoTravel:RequestConfirmation(doer)
	SendModRPCToClient(
		GetClientModRPC("AdventureMode", "Adventure???"),
		doer.userid,
		self.inst.GUID,
		"teleportato"
	)
end

function TeleportatoTravel:UpdateActivationAvailability()
	if not self.activating then
		self.inst.components.activatable.inactive = true
	end
end

function TeleportatoTravel:ScheduleProgressCheck()
	if not self.activating and self.progresschecktask == nil then
		self.progresschecktask = self.inst:DoTaskInTime(0, RunProgressCheck, self)
	end
end

function TeleportatoTravel:TrackPlayer(player)
	if self.playerdeathcallbacks[player] ~= nil then
		return
	end

	local function OnBecameGhost()
		self:ScheduleProgressCheck()
	end
	self.playerdeathcallbacks[player] = OnBecameGhost
	self.inst:ListenForEvent("ms_becameghost", OnBecameGhost, player)
end

function TeleportatoTravel:StopTrackingPlayer(player)
	local callback = self.playerdeathcallbacks[player]
	if callback ~= nil then
		self.inst:RemoveEventCallback("ms_becameghost", callback, player)
		self.playerdeathcallbacks[player] = nil
	end
end

function TeleportatoTravel:OnRemoveFromEntity()
	self.inst:RemoveEventCallback("ms_playerspawn", self.onplayerspawned, TheWorld)
	self.inst:RemoveEventCallback("master_secondaryplayerschanged", self.onsecondaryplayerschanged, TheWorld)
	self.inst:RemoveEventCallback("ms_playerleft", self.onplayerleft, TheWorld)
	local players = {}
	for player in pairs(self.playerdeathcallbacks) do
		players[#players + 1] = player
	end
	for _, player in ipairs(players) do
		self:StopTrackingPlayer(player)
	end
	if self.progresschecktask ~= nil then
		self.progresschecktask:Cancel()
	end
	if self.laughtask ~= nil then
		self.laughtask:Cancel()
	end
	if self.advancetask ~= nil then
		self.advancetask:Cancel()
	end
	self.progresschecktask = nil
	self.laughtask = nil
	self.advancetask = nil
end

TeleportatoTravel.OnRemoveEntity = TeleportatoTravel.OnRemoveFromEntity

function TeleportatoTravel:GetDebugString()
	local confirmedcount, playercount = self:GetActivationProgress()
	return string.format("confirmed=%d/%d activating=%s", confirmedcount, playercount, tostring(self.activating))
end

return TeleportatoTravel
