local SLOT_ORDER = { 1, 2, 3, 4 }

local function IsValidUserId(userid)
	return userid ~= nil and userid ~= ""
end

local function GetCurrentSessionId()
	local sessionid = TheWorld ~= nil and TheWorld.meta ~= nil and TheWorld.meta.session_identifier or nil
	return type(sessionid) == "string" and sessionid ~= "" and sessionid or nil
end

local function CopySlotRecords(records)
	if type(records) ~= "table" then
		return nil
	end

	local out = {}
	local hasany = false
	for _, slot in ipairs(SLOT_ORDER) do
		if type(records[slot]) == "table" then
			out[slot] = deepcopy(records[slot])
			hasany = true
		end
	end
	return hasany and out or nil
end

local function BuildSlotRecords(container)
	local out = {}
	local hasany = false
	for _, slot in ipairs(SLOT_ORDER) do
		local item = container.components.container:GetItemInSlot(slot)
		if item ~= nil then
			out[slot] = item:GetSaveRecord()
			hasany = true
		end
	end
	return hasany and out or nil
end

local function LoadSlotRecords(container, records)
	if type(records) ~= "table" then
		return
	end

	for _, slot in ipairs(SLOT_ORDER) do
		local record = records[slot]
		if type(record) == "table" then
			local item = SpawnSaveRecord(record)
			if item ~= nil then
				container.components.container:GiveItem(item, slot)
			end
		end
	end
end

local function ReplaceEyebones(record)
	if record.prefab == "chester_eyebone" then
		return { prefab = "ash" }
	end

	for key, value in pairs(record) do
		if type(value) == "table" then
			record[key] = ReplaceEyebones(value)
		end
	end
	return record
end

local function ClearWobyInventory(record)
	local wobydata = record.data.woby ~= nil and record.data.woby.data or nil
	if wobydata == nil then
		return
	end

	if wobydata.container ~= nil then
		wobydata.container.items = {}
	end

	if wobydata.wobyrack ~= nil then
		wobydata.wobyrack.info = nil
		local contents = wobydata.wobyrack.contents
		if contents ~= nil and contents.container ~= nil then
			contents.container.items = {}
		end
	end
end

local function FilterInventory(record, slotrecords)
	if type(record) ~= "table" or type(record.data) ~= "table" then
		return record
	end

	local out = deepcopy(record)
	out.data.inventory = out.data.inventory or {}
	out.data.inventory.items = {}
	out.data.inventory.equip = {}
	out.data.inventory.activeitem = nil
	out.data.sleepinghandsitem = nil
	out.data.sleepingactiveitem = nil

	for index, slot in ipairs(SLOT_ORDER) do
		local itemrecord = slotrecords ~= nil and slotrecords[slot] or nil
		if type(itemrecord) == "table" then
			out.data.inventory.items[index] = ReplaceEyebones(deepcopy(itemrecord))
		end
	end
	ClearWobyInventory(out)
	return out
end

local TeleportatoStore = Class(function(self, inst)
	self.inst = inst
	self.playerstores = {}
	self.playercontainers = {}
	self.containercallbacks = {}
	self.oncontainerchangedfn = nil
end)

function TeleportatoStore:SetOnContainerChangedFn(fn)
	self.oncontainerchangedfn = fn
end

function TeleportatoStore:NotifyContainerChanged()
	self.oncontainerchangedfn(self.inst)
end

function TeleportatoStore:SaveContainer(userid, container)
	self.playerstores[userid] = BuildSlotRecords(container)
end

function TeleportatoStore:UntrackContainer(container)
	local callbacks = self.containercallbacks[container]
	if callbacks ~= nil then
		self.inst:RemoveEventCallback("onremove", callbacks.onremove, container)
		self.inst:RemoveEventCallback("onclose", callbacks.onclose, container)
		self.containercallbacks[container] = nil
	end
end

function TeleportatoStore:TrackContainer(userid, container)
	local function OnRemove()
		if self.playercontainers[userid] == container then
			self.playercontainers[userid] = nil
		end
		self:UntrackContainer(container)
		self:NotifyContainerChanged()
	end

	local function OnClose()
		self:SaveContainer(userid, container)
		self:NotifyContainerChanged()
	end

	self.playercontainers[userid] = container
	self.containercallbacks[container] = { onremove = OnRemove, onclose = OnClose }
	self.inst:ListenForEvent("onremove", OnRemove, container)
	self.inst:ListenForEvent("onclose", OnClose, container)
end

function TeleportatoStore:GetContainer(userid, create)
	local container = self.playercontainers[userid]
	if container ~= nil and container:IsValid() then
		return container
	end
	if not create then
		return nil
	end

	container = SpawnPrefab("teleportato_player_container")
	local x, y, z = self.inst.Transform:GetWorldPosition()
	container.Transform:SetPosition(x, y, z)
	container._userid = userid
	container._base = self.inst
	container._teleportato_base:set(self.inst)
	LoadSlotRecords(container, self.playerstores[userid])
	self:TrackContainer(userid, container)
	return container
end

function TeleportatoStore:Open(doer)
	local container = self:GetContainer(doer.userid, true)
	container.components.container:Open(doer)
	if container.components.container:IsOpenedBy(doer) then
		return true
	end
	self:NotifyContainerChanged()
	return false
end

function TeleportatoStore:GetSlotRecords(userid)
	local container = self:GetContainer(userid, false)
	if container ~= nil then
		local records = BuildSlotRecords(container)
		self.playerstores[userid] = records
		return records
	end
	return CopySlotRecords(self.playerstores[userid])
end

function TeleportatoStore:HasOpenContainer()
	for _, container in pairs(self.playercontainers) do
		if container ~= nil and container:IsValid() and container.components.container:IsOpen() then
			return true
		end
	end
	return false
end

function TeleportatoStore:CloseAll()
	for userid, container in pairs(self.playercontainers) do
		if container ~= nil and container:IsValid() then
			self:SaveContainer(userid, container)
			container.components.container:Close()
		end
	end
end

function TeleportatoStore:RemoveAll()
	local containers = {}
	for userid, container in pairs(self.playercontainers) do
		containers[#containers + 1] = { userid = userid, container = container }
	end

	for _, entry in ipairs(containers) do
		local container = entry.container
		if container ~= nil and container:IsValid() then
			self:SaveContainer(entry.userid, container)
			self:UntrackContainer(container)
			container:Remove()
		end
	end
	self.playercontainers = {}
end

function TeleportatoStore:FilterSession(session)
	if session == nil or not IsValidUserId(session.userid) then
		return session
	end

	local store = self:GetSlotRecords(session.userid)
	local success, record = RunInSandboxSafe(session.data or "")
	if not success or type(record) ~= "table" or type(record.prefab) ~= "string" then
		return nil
	end
	if record.data == nil and session.mode == "character_only" then
		record.data = {}
	end
	if type(record.data) ~= "table" then
		return nil
	end

	local out = deepcopy(session)
	out.data = DataDumper(FilterInventory(record, store), nil, BRANCH ~= "dev")
	return out
end

function TeleportatoStore:BuildPlayerSessions()
	local sessions = {}
	local seen = {}
	local origin_session_id = GetCurrentSessionId()

	for _, player in ipairs(AllPlayers) do
		if IsValidUserId(player.userid) and player.prefab ~= nil then
			local record = FilterInventory(player:GetSaveRecord(), self:GetSlotRecords(player.userid))
			sessions[#sessions + 1] = {
				userid = player.userid,
				prefab = player.prefab,
				data = DataDumper(record, nil, BRANCH ~= "dev"),
				metadata = DataDumper({ character = player.prefab }, nil, BRANCH ~= "dev"),
				mode = "full",
				origin_session_id = origin_session_id,
			}
			seen[player.userid] = true
		end
	end

	local run = ShardGameIndex.adventure:GetState()
	if run ~= nil then
		-- A player can miss an entire chapter while waiting to reconnect.
		local pending = run.pending_player_session_id == origin_session_id and run.pending_player_sessions or nil
		local cached = ShardWorldIndex:MergeSessionLists(run.adventure_player_sessions, pending)
		for _, session in ipairs(cached or {}) do
			if IsValidUserId(session.userid) and not seen[session.userid] then
				local filtered = self:FilterSession(session)
				if not filtered then
					return nil
				end
				sessions[#sessions + 1] = filtered
				seen[session.userid] = true
			end
		end
	end
	return sessions
end

function TeleportatoStore:BuildSaveData()
	local data = {}
	local userids = {}
	for userid in pairs(self.playerstores) do
		userids[userid] = true
	end
	for userid in pairs(self.playercontainers) do
		userids[userid] = true
	end

	for userid in pairs(userids) do
		local records = self:GetSlotRecords(userid)
		if records ~= nil then
			data[userid] = records
		end
	end
	return next(data) ~= nil and data or nil
end

function TeleportatoStore:LoadData(data)
	self.playerstores = {}
	local stores = data ~= nil and data.playerstores or nil
	if type(stores) == "table" then
		for userid, records in pairs(stores) do
			if type(userid) == "string" then
				self.playerstores[userid] = CopySlotRecords(records)
			end
		end
	end
end

function TeleportatoStore:LoadLegacyData(data)
	if data ~= nil and data.playerstores ~= nil then
		self:LoadData({ playerstores = data.playerstores })
	end
end

function TeleportatoStore:OnSave()
	local stores = self:BuildSaveData()
	return stores ~= nil and { playerstores = stores } or nil
end

function TeleportatoStore:OnLoad(data)
	self:LoadData(data)
end

function TeleportatoStore:OnRemoveFromEntity()
	self:RemoveAll()
end

TeleportatoStore.OnRemoveEntity = TeleportatoStore.OnRemoveFromEntity

function TeleportatoStore:GetDebugString()
	return string.format("stores=%d containers=%d", GetTableSize(self.playerstores), GetTableSize(self.playercontainers))
end

return TeleportatoStore
