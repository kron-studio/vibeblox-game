--!strict
-- สัตว์เวท (Summon): สุ่มไข่ด้วย Gems (สุ่ม 1 / 3, ไข่ปลดตามด่าน), ใส่/ถอดทีม, ปล่อยสัตว์ (ได้ Coins ตาม SellValue),
-- EXP/เลเวล (ตันตามความหายาก) · บทบาท Defender / Attacker / Supporter (Supporter ฟื้น HP เจ้าของตอนตี)
-- ตัวสัตว์เดินตามเจ้าของและตีมอนรอบตัว: ระยะใกล้วิ่งเข้าไปตี · ระยะไกลยืนห่างแล้วยิง
-- สัตว์มี HP — มอนตีได้ (ลำดับเป้าดู Config.ROLES) ตายแล้วเกิดใหม่ตาม RespawnTime
--   services.SummonService.targetsNear(position, radius) → { SummonTarget }
--   services.SummonService.damageSummon(target, amount)
-- ส่งข้อมูลให้ UI ผ่าน Attribute "SummonsJson" / "EquippedJson"

local HttpService = game:GetService("HttpService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Config = require(ReplicatedStorage.Shared.Config)
local Net = require(ReplicatedStorage.Shared.Net)
local Formulas = require(ReplicatedStorage.Shared.Modules.Formulas)
local RateLimit = require(ReplicatedStorage.Shared.Modules.RateLimit)
local Theme = require(ReplicatedStorage.Shared.Modules.Theme)

local TICK = 0.1
local TELEPORT_DISTANCE = 80
local MAX_ID_LENGTH = 16

-- หน้าตาชั่วคราวตามระยะโจมตี (สีตามธาตุ, ป้ายชื่อสีตามความหายาก)
local VISUALS: { [string]: any } = {
	Melee = { Size = Vector3.new(2.4, 2.4, 3), Shape = Enum.PartType.Block, Hover = 0 },
	Ranged = { Size = Vector3.new(2.2, 2.2, 2.2), Shape = Enum.PartType.Ball, Hover = 2.5 },
}

type Follower = {
	id: string,
	model: Model,
	root: BasePart,
	align: AlignPosition,
	orient: AlignOrientation,
	label: TextLabel,
	healthFill: Frame,
	halfHeight: number,
	hover: number,
	lastAttack: number,
	owner: Player,
	role: string,
	health: number,
	maxHealth: number,
	dead: boolean,
	respawnAt: number,
}

export type SummonTarget = { follower: Follower, position: Vector3, priority: number }

local SummonService = {}
local PlayerData, EnemyService

local followers: { [Player]: { [string]: Follower } } = {}
local rng = Random.new()
local folder: Folder
local attackFx: UnreliableRemoteEvent

local function countSummons(data: any): number
	local count = 0
	for _ in data.Summons do
		count += 1
	end
	return count
end

-- สุ่มระดับตาม Rates ของไข่ แล้วสุ่มตัวในระดับนั้น
local function rollKind(egg: any): string
	local total = 0
	for _, rarity in Config.RARITY_ORDER do
		total += egg.Rates[rarity] or 0
	end
	local pick = rng:NextNumber(0, total)
	local chosen = Config.RARITY_ORDER[1]
	for _, rarity in Config.RARITY_ORDER do
		local weight = egg.Rates[rarity] or 0
		if weight > 0 then
			pick -= weight
			chosen = rarity
			if pick <= 0 then
				break
			end
		end
	end
	local pool = {}
	for _, kind in egg.Creatures do
		local def = (Config.SUMMONS :: any)[kind]
		if def and def.Rarity == chosen then
			table.insert(pool, kind)
		end
	end
	if #pool == 0 then
		pool = table.clone(egg.Creatures)
	end
	return pool[rng:NextInteger(1, #pool)]
end

local function labelText(entry: any): string
	local def = (Config.SUMMONS :: any)[entry.Kind]
	return `{def.Name} Lv.{entry.Level}`
end

local function createFollower(player: Player, id: string, entry: any, position: Vector3): Follower
	local def = (Config.SUMMONS :: any)[entry.Kind]
	local visual = VISUALS[def.AttackType]
	local elementColor = Theme.ELEMENT_COLORS[def.Element] or Theme.TEXT
	local rarityColor = Theme.RARITY_COLORS[def.Rarity] or Theme.TEXT
	local rarityRank = table.find(Config.RARITY_ORDER, def.Rarity) or 1
	local glows = rarityRank >= 3 -- Epic ขึ้นไปเรืองแสง

	local model = Instance.new("Model")
	model.Name = def.Name
	local root = Instance.new("Part")
	root.Name = "Root"
	root.Shape = visual.Shape
	root.Size = visual.Size
	root.Color = elementColor
	root.Material = if glows then Enum.Material.Neon else Enum.Material.SmoothPlastic
	root.CanCollide = false
	root.CanTouch = false
	root.CanQuery = false
	root.CFrame = CFrame.new(position)
	root.Parent = model
	model.PrimaryPart = root

	for _, side in { -1, 1 } do
		local eye = Instance.new("Part")
		eye.Size = Vector3.new(0.35, 0.35, 0.1)
		eye.Color = Color3.new(1, 1, 1)
		eye.Material = Enum.Material.Neon
		eye.CanCollide = false
		eye.CanTouch = false
		eye.CanQuery = false
		eye.Massless = true
		eye.CFrame = root.CFrame
			* CFrame.new(side * visual.Size.X * 0.2, visual.Size.Y * 0.18, -visual.Size.Z / 2 - 0.03)
		local weld = Instance.new("WeldConstraint")
		weld.Part0 = root
		weld.Part1 = eye
		weld.Parent = eye
		eye.Parent = model
	end
	if glows then
		local light = Instance.new("PointLight")
		light.Color = rarityColor
		light.Range = 8 + rarityRank
		light.Brightness = 1.5
		light.Parent = root
	end

	local attachment = Instance.new("Attachment")
	attachment.Parent = root
	local align = Instance.new("AlignPosition")
	align.Mode = Enum.PositionAlignmentMode.OneAttachment
	align.Attachment0 = attachment
	align.MaxForce = math.huge
	align.MaxVelocity = 20
	align.Responsiveness = 40
	align.Position = position
	align.Parent = root
	local orient = Instance.new("AlignOrientation")
	orient.Mode = Enum.OrientationAlignmentMode.OneAttachment
	orient.Attachment0 = attachment
	orient.MaxTorque = math.huge
	orient.Responsiveness = 30
	orient.Parent = root

	local gui = Instance.new("BillboardGui")
	gui.Size = UDim2.fromOffset(120, 30)
	gui.StudsOffset = Vector3.new(0, visual.Size.Y / 2 + 1.2, 0)
	gui.MaxDistance = 60
	gui.Parent = root
	local label = Instance.new("TextLabel")
	label.Size = UDim2.fromScale(1, 0.7)
	label.BackgroundTransparency = 1
	label.Font = Enum.Font.FredokaOne
	label.TextScaled = true
	label.TextColor3 = rarityColor
	label.TextStrokeTransparency = 0.3
	label.Text = labelText(entry)
	label.Parent = gui
	local barBack = Instance.new("Frame")
	barBack.Position = UDim2.fromScale(0.15, 0.76)
	barBack.Size = UDim2.fromScale(0.7, 0.2)
	barBack.BackgroundColor3 = Color3.fromRGB(30, 20, 30)
	barBack.BorderSizePixel = 0
	barBack.Parent = gui
	local fill = Instance.new("Frame")
	fill.Size = UDim2.fromScale(1, 1)
	fill.BackgroundColor3 = Color3.fromRGB(110, 230, 90)
	fill.BorderSizePixel = 0
	fill.Parent = barBack

	model.Parent = folder
	pcall(function()
		root:SetNetworkOwner(nil)
	end)
	local stats = Formulas.summonStats(entry.Kind, entry.Level)
	local maxHealth = if stats then stats.MaxHealth else Config.SUMMON_BASE_HEALTH
	return {
		id = id,
		model = model,
		root = root,
		align = align,
		orient = orient,
		label = label,
		healthFill = fill,
		halfHeight = visual.Size.Y / 2,
		hover = visual.Hover,
		lastAttack = 0,
		owner = player,
		role = if stats then stats.Role else "Attacker",
		health = maxHealth,
		maxHealth = maxHealth,
		dead = false,
		respawnAt = 0,
	}
end

local function ownerRoot(player: Player): BasePart?
	local character = player.Character
	local humanoid = character and character:FindFirstChildOfClass("Humanoid")
	local root = character and character:FindFirstChild("HumanoidRootPart") :: BasePart?
	if humanoid and root and humanoid.Health > 0 then
		return root
	end
	return nil
end

-- ให้ตัวสัตว์ในโลกตรงกับทีมปัจจุบัน
local function refreshFollowers(player: Player)
	local data = PlayerData.get(player)
	if not data then
		return
	end
	local list = followers[player] or {}
	followers[player] = list
	local wanted = {}
	for _, id in data.Equipped do
		wanted[id] = true
	end
	for id, follower in list do
		if not wanted[id] then
			follower.model:Destroy()
			list[id] = nil
		end
	end
	local root = ownerRoot(player)
	for _, id in data.Equipped do
		local entry = data.Summons[id]
		if entry then
			local follower = list[id]
			if follower then
				follower.label.Text = labelText(entry)
				local stats = Formulas.summonStats(entry.Kind, entry.Level)
				if stats and stats.MaxHealth ~= follower.maxHealth then
					follower.health =
						math.min(follower.health + stats.MaxHealth - follower.maxHealth, stats.MaxHealth)
					follower.maxHealth = stats.MaxHealth
				end
			elseif root then
				list[id] = createFollower(
					player,
					id,
					entry,
					root.Position + Vector3.new(rng:NextNumber(-3, 3), 0, 3)
				)
			end
		end
	end
end

local function sync(player: Player)
	local data = PlayerData.get(player)
	if not data then
		return
	end
	player:SetAttribute("SummonsJson", HttpService:JSONEncode(data.Summons))
	player:SetAttribute("EquippedJson", HttpService:JSONEncode(data.Equipped))
	refreshFollowers(player)
end

local function summon(player: Player, eggId: unknown, count: unknown): (boolean, any)
	if type(eggId) ~= "string" or type(count) ~= "number" or not table.find(Config.ROLL_COUNTS, count) then
		return false, nil
	end
	local egg = (Config.EGGS :: any)[eggId]
	local data = PlayerData.get(player)
	if not egg or not data then
		return false, nil
	end
	if data.StageUnlocked < (egg.UnlockStage or 1) then
		return false, `ไข่นี้ปลดเมื่อเปิดด่าน {egg.UnlockStage}`
	end
	local price = egg.Price * count
	if data.Gems < price then
		return false, `ต้องใช้ {Formulas.format(price)} Gems`
	end
	if countSummons(data) + count > Config.MAX_SUMMONS then
		return false,
			`กระเป๋าเต็ม (สูงสุด {Config.MAX_SUMMONS} ตัว) ปล่อยสัตว์บางตัวก่อน`
	end
	local results = {}
	PlayerData.update(player, function(d)
		d.Gems -= price
		for _ = 1, count do
			local id = tostring(d.NextSummonId)
			local kind = rollKind(egg)
			d.NextSummonId += 1
			d.Summons[id] = { Kind = kind, Level = 1, XP = 0 }
			if #d.Equipped < Config.MAX_EQUIPPED then
				table.insert(d.Equipped, id)
			end
			table.insert(results, { Id = id, Kind = kind })
		end
	end)
	sync(player)
	return true, results
end

local function validId(id: unknown): boolean
	return type(id) == "string" and #id <= MAX_ID_LENGTH
end

local function setEquipped(player: Player, id: unknown, equip: unknown): (boolean, string?)
	if not validId(id) or type(equip) ~= "boolean" then
		return false
	end
	local data = PlayerData.get(player)
	if not data or not data.Summons[id :: string] then
		return false
	end
	local index = table.find(data.Equipped, id :: string)
	if equip then
		if index then
			return true
		end
		if #data.Equipped >= Config.MAX_EQUIPPED then
			return false, `ทีมเต็ม ({Config.MAX_EQUIPPED} ตัว)`
		end
	elseif not index then
		return true
	end
	PlayerData.update(player, function(d)
		if equip then
			table.insert(d.Equipped, id :: string)
		else
			table.remove(d.Equipped, index :: number)
		end
	end)
	sync(player)
	return true
end

-- ปล่อยสัตว์ (ลบถาวร) — ต้องถอดออกจากทีมก่อน
local function release(player: Player, id: unknown): (boolean, string?)
	if not validId(id) then
		return false
	end
	local data = PlayerData.get(player)
	if not data or not data.Summons[id :: string] then
		return false
	end
	if table.find(data.Equipped, id :: string) then
		return false, "ถอดออกจากทีมก่อน"
	end
	local entry = data.Summons[id :: string]
	local stats = Formulas.summonStats(entry.Kind, entry.Level)
	local coins = if stats then stats.SellValue else 0
	PlayerData.update(player, function(d)
		d.Summons[id :: string] = nil
		d.Coins += coins
	end)
	sync(player)
	if coins > 0 then
		Net.event("Notify")
			:FireClient(
				player,
				`ปล่อยสัตว์ได้ {Formulas.format(coins)} Coins`,
				"Good"
			)
	end
	return true
end

-- EnemyService เรียกตอนเจ้าของได้รางวัลจากมอน
function SummonService.grantXP(player: Player, amount: number)
	local data = PlayerData.get(player)
	local xp = math.floor(amount + 0.5)
	if not data or xp <= 0 or #data.Equipped == 0 then
		return
	end
	PlayerData.update(player, function(d)
		for _, id in d.Equipped do
			local entry = d.Summons[id]
			local stats = entry and Formulas.summonStats(entry.Kind, entry.Level)
			if entry and stats and entry.Level < stats.MaxLevel then
				entry.XP += xp
				while entry.Level < stats.MaxLevel and entry.XP >= Formulas.summonXpToNext(entry.Level) do
					entry.XP -= Formulas.summonXpToNext(entry.Level)
					entry.Level += 1
				end
				if entry.Level >= stats.MaxLevel then
					entry.XP = 0
				end
			end
		end
	end)
	sync(player)
end

local function updateHealthBar(follower: Follower)
	follower.healthFill.Size = UDim2.fromScale(math.clamp(follower.health / follower.maxHealth, 0, 1), 1)
end

-- มอนหาเป้าที่เป็นสัตว์รอบตัว (EnemyService เลือกตาม priority แล้วระยะ)
function SummonService.targetsNear(position: Vector3, radius: number): { SummonTarget }
	local result = {}
	local flatPosition = Vector3.new(position.X, 0, position.Z)
	for _, list in followers do
		for _, follower in list do
			if not follower.dead then
				local here = follower.root.Position
				if (Vector3.new(here.X, 0, here.Z) - flatPosition).Magnitude <= radius then
					local role = (Config.ROLES :: any)[follower.role] or Config.ROLES.Attacker
					table.insert(
						result,
						{ follower = follower, position = here, priority = role.TargetPriority }
					)
				end
			end
		end
	end
	return result
end

function SummonService.isAlive(target: SummonTarget): boolean
	return not target.follower.dead and target.follower.model.Parent ~= nil
end

function SummonService.damageSummon(target: SummonTarget, amount: number)
	local follower = target.follower
	if follower.dead then
		return
	end
	follower.health -= math.max(1, math.floor(amount + 0.5))
	if follower.health > 0 then
		updateHealthBar(follower)
		return
	end
	-- ตาย → ซ่อนตัว แล้วเกิดใหม่ตาม RespawnTime ของบทบาท
	local role = (Config.ROLES :: any)[follower.role] or Config.ROLES.Attacker
	follower.dead = true
	follower.respawnAt = os.clock() + role.RespawnTime
	follower.model.Parent = nil
	Net.event("Notify"):FireClient(
		follower.owner,
		`{follower.model.Name} ล้ม! เกิดใหม่ใน {role.RespawnTime} วิ`,
		"Bad"
	)
end

local function revive(follower: Follower, at: Vector3)
	follower.dead = false
	follower.health = follower.maxHealth
	follower.root.CFrame = CFrame.new(at)
	follower.align.Position = at
	follower.model.Parent = folder
	updateHealthBar(follower)
end

local function slotOffset(index: number, count: number): Vector3
	return Vector3.new((index - (count + 1) / 2) * 4, 0, 5)
end

local function thinkFor(player: Player, list: { [string]: Follower }, now: number)
	local data = PlayerData.get(player)
	local owner = ownerRoot(player)
	if not data or not owner then
		return
	end
	local ownerPosition = owner.Position
	local groundY = ownerPosition.Y - 3
	local rebirth = Formulas.rebirthMultiplier(data.Rebirths)
	local target = EnemyService.findNearest(ownerPosition, Config.SUMMON_RANGE)
	local count = #data.Equipped

	for index, id in data.Equipped do
		local follower = list[id]
		local entry = data.Summons[id]
		local stats = entry and Formulas.summonStats(entry.Kind, entry.Level)
		if follower and follower.dead and now >= follower.respawnAt then
			revive(follower, ownerPosition + Vector3.new(0, follower.hover, 3))
		end
		if follower and stats and not follower.dead then
			local y = groundY + follower.halfHeight + follower.hover
			local here = follower.root.Position
			local slot = (owner.CFrame * CFrame.new(slotOffset(index, count))).Position
			slot = Vector3.new(slot.X, y, slot.Z)
			if (here - slot).Magnitude > TELEPORT_DISTANCE then
				follower.root.CFrame = CFrame.new(slot)
				here = slot
			end
			follower.align.MaxVelocity = stats.Speed

			if target and target.dead then
				target = EnemyService.findNearest(ownerPosition, Config.SUMMON_RANGE)
			end
			if target then
				local targetPosition = target.root.Position
				local goal = Vector3.new(targetPosition.X, y, targetPosition.Z)
				local offset = Vector3.new(goal.X - here.X, 0, goal.Z - here.Z)
				local reach = target.radius + stats.Reach
				if offset.Magnitude > reach then
					follower.align.Position = goal - offset.Unit * reach * 0.8
				else
					follower.align.Position = Vector3.new(here.X, y, here.Z)
					if now - follower.lastAttack >= stats.AttackCooldown then
						follower.lastAttack = now
						local color = Theme.ELEMENT_COLORS[stats.Element] or Theme.TEXT
						local style = if stats.AttackType == "Ranged" then "Bolt" else "Slash"
						attackFx:FireAllClients(here, targetPosition, color, style)
						EnemyService.damage(target, stats.Damage * rebirth, player, "Summon")
						if stats.Heal > 0 then
							local humanoid = (owner.Parent :: Model):FindFirstChildOfClass("Humanoid")
							if humanoid and humanoid.Health > 0 then
								humanoid.Health = math.min(
									humanoid.MaxHealth,
									humanoid.Health + humanoid.MaxHealth * stats.Heal
								)
							end
						end
					end
				end
				if offset.Magnitude > 0.5 then
					follower.orient.CFrame = CFrame.lookAt(here, goal).Rotation
				end
			else
				follower.align.Position = slot
				follower.orient.CFrame = owner.CFrame.Rotation
			end
		end
	end
end

function SummonService.Init(services)
	PlayerData = services.PlayerData
	EnemyService = services.EnemyService
end

function SummonService.Start()
	folder = Instance.new("Folder")
	folder.Name = "Summons"
	folder.Parent = workspace
	attackFx = Net.unreliable("AttackFx")

	local allowSummon = RateLimit.new(3)
	local allowManage = RateLimit.new(10)

	Net.func("Summon").OnServerInvoke = function(player: Player, eggId: unknown, count: unknown)
		if not allowSummon(player) then
			return false, nil
		end
		return summon(player, eggId, count)
	end
	Net.func("EquipSummon").OnServerInvoke = function(player: Player, id: unknown, equip: unknown)
		if not allowManage(player) then
			return false
		end
		return setEquipped(player, id, equip)
	end
	Net.func("ReleaseSummon").OnServerInvoke = function(player: Player, id: unknown)
		if not allowManage(player) then
			return false
		end
		return release(player, id)
	end

	local function onPlayer(player: Player)
		player.CharacterAdded:Connect(function(character)
			character:WaitForChild("HumanoidRootPart")
			refreshFollowers(player)
		end)
	end
	Players.PlayerAdded:Connect(onPlayer)
	for _, player in Players:GetPlayers() do
		onPlayer(player)
	end
	PlayerData.Loaded:Connect(sync)
	for _, player in Players:GetPlayers() do
		if PlayerData.get(player) then
			sync(player)
		end
	end
	Players.PlayerRemoving:Connect(function(player)
		local list = followers[player]
		if list then
			for _, follower in list do
				follower.model:Destroy()
			end
		end
		followers[player] = nil
	end)

	while true do
		task.wait(TICK)
		local now = os.clock()
		for player, list in followers do
			local ok, err = pcall(thinkFor, player, list, now)
			if not ok then
				warn(`[SummonService] AI พัง: {err}`)
			end
		end
	end
end

return SummonService
