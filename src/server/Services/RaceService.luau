--!strict
-- เผ่า: เลือกครั้งแรก, เปลี่ยนเผ่าด้วย Rebirth Token (คืน point ทั้งหมด), ปุ่ม dev เปลี่ยนได้อิสระ
-- ใส่ค่าพลัง (HP/ความเร็ว) ให้ตัวละคร · เซฟเก่าที่เป็นเผ่าที่ถูกลบ (Vampire/Lich/Fairy) → คืน point แล้วให้เลือกใหม่
-- ค่าพลังคำนวณใหม่เองทุกครั้งที่เผ่า/เลเวล/skill เปลี่ยน (ร่างกายตามเผ่าอยู่ที่ RaceLookService)

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local Config = require(ReplicatedStorage.Shared.Config)
local Net = require(ReplicatedStorage.Shared.Net)
local Formulas = require(ReplicatedStorage.Shared.Modules.Formulas)
local RateLimit = require(ReplicatedStorage.Shared.Modules.RateLimit)
local Theme = require(ReplicatedStorage.Shared.Modules.Theme)

local STAT_FIELDS = { "Race", "Level", "StatHealth", "StatSpeed", "RaceSkillsJson" }

local RaceService = {}
local PlayerData, SkillService

local function isDev(player: Player): boolean
	return RunService:IsStudio() or table.find(Config.DEV_USER_IDS, player.UserId) ~= nil
end

local function isValidRace(race: unknown): boolean
	return type(race) == "string" and (Config.RACES :: any)[race] ~= nil
end

local function updateTag(character: Model, data: any)
	local head = character:FindFirstChild("Head")
	if not head then
		return
	end
	local tag = head:FindFirstChild("RaceTag") :: BillboardGui?
	if not tag then
		local gui = Instance.new("BillboardGui")
		gui.Name = "RaceTag"
		gui.Size = UDim2.fromOffset(160, 26)
		gui.StudsOffset = Vector3.new(0, 2.4, 0)
		gui.MaxDistance = 90
		local label = Instance.new("TextLabel")
		label.Name = "Label"
		label.Size = UDim2.fromScale(1, 1)
		label.BackgroundTransparency = 1
		label.Font = Enum.Font.FredokaOne
		label.TextScaled = true
		label.TextStrokeTransparency = 0.3
		label.Parent = gui
		gui.Parent = head
		tag = gui
	end
	local label = (tag :: BillboardGui):FindFirstChild("Label") :: TextLabel
	local race = Formulas.race(data.Race)
	label.Text = `{race.Name} · Lv.{data.Level}`
	label.TextColor3 = Theme.RACE_COLORS[data.Race] or Theme.TEXT
end

function RaceService.applyStats(player: Player)
	local character = player.Character
	local data = PlayerData.get(player)
	if not character or not data then
		return
	end
	local humanoid = character:FindFirstChildOfClass("Humanoid")
	if not humanoid or humanoid.Health <= 0 then
		return
	end
	local stats = Formulas.playerStats(data)
	local ratio = humanoid.Health / math.max(humanoid.MaxHealth, 1)
	humanoid.MaxHealth = stats.MaxHealth
	humanoid.Health = math.clamp(stats.MaxHealth * ratio, 1, stats.MaxHealth)
	humanoid.WalkSpeed = stats.WalkSpeed
	updateTag(character, data)
end

local function setRace(player: Player, race: string)
	local data = PlayerData.get(player)
	if data and data.Race ~= "" and data.Race ~= race then
		SkillService.refundRaceSkills(player) -- สกิลเผ่าเดิมใช้ไม่ได้แล้ว คืน point
	end
	PlayerData.update(player, function(d)
		d.Race = race
	end)
	Net.event("Notify"):FireClient(player, `คุณคือเผ่า {race} แล้ว!`, "Good")
end

-- ผู้เล่นทั่วไปเปลี่ยนเผ่า: จ่าย Rebirth Token แล้วคืน Skill Points ทั้งหมด (GDD 3.1)
local function changeRace(player: Player, race: string): (boolean, string?)
	local data = PlayerData.get(player)
	if not data or data.Race == "" then
		return false
	end
	if data.Race == race then
		return false, "เป็นเผ่านี้อยู่แล้ว"
	end
	local cost = Config.RACE_CHANGE_TOKEN_COST
	if data.RebirthTokens < cost then
		return false, `ต้องใช้ {cost} Rebirth Token`
	end
	PlayerData.update(player, function(d)
		d.RebirthTokens -= cost
	end)
	SkillService.refundAll(player)
	PlayerData.update(player, function(d)
		d.Race = race
	end)
	Net.event("Notify"):FireClient(
		player,
		`เปลี่ยนเป็นเผ่า {race} แล้ว! Skill Points คืนให้อัปใหม่`,
		"Good"
	)
	return true
end

-- เซฟเก่าที่เผ่าไม่มีแล้ว → คืน point ทั้งหมด แล้วล้างเผ่าให้เลือกใหม่ (ฟรี)
local function migrateRace(player: Player)
	local data = PlayerData.get(player)
	if data and data.Race ~= "" and not isValidRace(data.Race) then
		SkillService.refundAll(player)
		PlayerData.update(player, function(d)
			d.Race = ""
		end)
	end
end

function RaceService.Init(services)
	PlayerData = services.PlayerData
	SkillService = services.SkillService
end

function RaceService.Start()
	local allow = RateLimit.new(2)

	Net.func("ChooseRace").OnServerInvoke = function(player: Player, race: unknown)
		if not allow(player) or not isValidRace(race) then
			return false
		end
		local data = PlayerData.get(player)
		if not data or data.Race ~= "" then
			return false -- เลือกได้ครั้งเดียว
		end
		setRace(player, race :: string)
		return true
	end

	Net.func("ChangeRace").OnServerInvoke = function(player: Player, race: unknown)
		if not allow(player) or not isValidRace(race) then
			return false
		end
		return changeRace(player, race :: string)
	end

	Net.func("DevSetRace").OnServerInvoke = function(player: Player, race: unknown)
		if not isDev(player) or not allow(player) or not isValidRace(race) then
			return false
		end
		if not PlayerData.get(player) then
			return false
		end
		setRace(player, race :: string)
		return true
	end

	local function onPlayer(player: Player)
		player:SetAttribute("IsDev", isDev(player))
		for _, field in STAT_FIELDS do
			player:GetAttributeChangedSignal(field):Connect(function()
				RaceService.applyStats(player)
			end)
		end
		player.CharacterAdded:Connect(function(character)
			character:WaitForChild("Humanoid")
			character:WaitForChild("Head")
			RaceService.applyStats(player)
		end)
		if player.Character then
			task.spawn(RaceService.applyStats, player)
		end
	end
	Players.PlayerAdded:Connect(onPlayer)
	for _, player in Players:GetPlayers() do
		onPlayer(player)
	end
	PlayerData.Loaded:Connect(function(player)
		migrateRace(player)
		RaceService.applyStats(player)
	end)
	for _, player in Players:GetPlayers() do
		migrateRace(player)
	end
end

return RaceService
