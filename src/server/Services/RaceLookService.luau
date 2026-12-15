--!strict
-- ร่างกายเพิ่มตามเผ่า (โมเดลชั่วคราวจาก Part เชื่อมกับตัวละคร — ทุกคนเห็น)
--   Undine ครีบหู+ผ้าคลุมน้ำ · Elf หูแหลม · Dragon ปีก+เขา+หาง · Angel ปีกขาว+วงแหวนเรืองแสง · Demon เขา+หาง
-- เปลี่ยนเป็นโมเดลจริง: แก้ฟังก์ชันในตาราง BUILDERS ของเผ่านั้น

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Theme = require(ReplicatedStorage.Shared.Modules.Theme)

local LOOK_NAME = "RaceLook"
local APPEARANCE_TIMEOUT = 3

local RaceLookService = {}

type Builder = (character: Model, look: Model, color: Color3) -> ()

local function bodyPart(character: Model, name: string): BasePart?
	local found = character:FindFirstChild(name)
	if not found and (name == "UpperTorso" or name == "LowerTorso") then
		found = character:FindFirstChild("Torso") -- R6
	end
	return if found and found:IsA("BasePart") then found else nil
end

-- สร้าง Part ติดกับส่วนของร่างกาย · offset = ตำแหน่งเทียบกับส่วนนั้น (หลังตัว = +Z)
local function attach(look: Model, base: BasePart, offset: CFrame, props: { [string]: any }): Part
	local p = Instance.new("Part")
	p.Anchored = false
	p.CanCollide = false
	p.CanQuery = false
	p.CanTouch = false
	p.Massless = true
	p.CastShadow = false
	p.TopSurface = Enum.SurfaceType.Smooth
	p.BottomSurface = Enum.SurfaceType.Smooth
	p.Material = Enum.Material.SmoothPlastic
	for key, value in props do
		(p :: any)[key] = value
	end
	p.CFrame = base.CFrame * offset
	local weld = Instance.new("WeldConstraint")
	weld.Part0 = base
	weld.Part1 = p
	weld.Parent = p
	p.Parent = look
	return p
end

local BUILDERS: { [string]: Builder } = {
	Elf = function(character, look)
		local head = bodyPart(character, "Head")
		if not head then
			return
		end
		for _, side in { -1, 1 } do
			attach(
				look,
				head,
				CFrame.new(side * (head.Size.X / 2 + 0.1), head.Size.Y * 0.1, 0.15)
					* CFrame.Angles(math.rad(25), 0, side * math.rad(-35)),
				{ Name = "Ear", Size = Vector3.new(0.12, 0.35, 1), Color = head.Color }
			)
		end
	end,

	Dragon = function(character, look, color)
		local torso = bodyPart(character, "UpperTorso")
		local head = bodyPart(character, "Head")
		local lower = bodyPart(character, "LowerTorso")
		if torso then
			for _, side in { -1, 1 } do
				attach(
					look,
					torso,
					CFrame.new(side * 2.1, 0.5, torso.Size.Z / 2 + 0.35)
						* CFrame.Angles(0, side * math.rad(-25), side * math.rad(20)),
					{ Name = "Wing", Size = Vector3.new(3.6, 2.4, 0.15), Color = color }
				)
				attach(
					look,
					torso,
					CFrame.new(side * 0.5, 0.4, torso.Size.Z / 2 + 0.15)
						* CFrame.Angles(0, 0, side * math.rad(20)),
					{
						Name = "WingArm",
						Size = Vector3.new(1.2, 0.3, 0.3),
						Color = color:Lerp(Color3.new(0, 0, 0), 0.3),
					}
				)
			end
		end
		if head then
			for _, side in { -1, 1 } do
				attach(
					look,
					head,
					CFrame.new(side * head.Size.X * 0.3, head.Size.Y / 2 + 0.2, 0.1)
						* CFrame.Angles(math.rad(-20), 0, side * math.rad(-15)),
					{
						Name = "Horn",
						Size = Vector3.new(0.22, 0.7, 0.22),
						Color = Color3.fromRGB(240, 225, 190),
					}
				)
			end
		end
		if lower then
			attach(
				look,
				lower,
				CFrame.new(0, -0.2, lower.Size.Z / 2 + 1.4)
					* CFrame.Angles(math.rad(-25), 0, 0)
					* CFrame.Angles(0, math.rad(90), 0),
				{
					Name = "Tail",
					Shape = Enum.PartType.Cylinder,
					Size = Vector3.new(2.8, 0.5, 0.5),
					Color = color,
				}
			)
		end
	end,

	Undine = function(character, look, color)
		local head = bodyPart(character, "Head")
		local torso = bodyPart(character, "UpperTorso")
		if head then
			for _, side in { -1, 1 } do
				attach(
					look,
					head,
					CFrame.new(side * (head.Size.X / 2 + 0.1), head.Size.Y * 0.05, 0.2)
						* CFrame.Angles(0, side * math.rad(-30), 0),
					{
						Name = "Fin",
						Size = Vector3.new(0.1, 0.9, 1.1),
						Color = color,
						Material = Enum.Material.Glass,
						Transparency = 0.3,
					}
				)
			end
		end
		if torso then
			attach(
				look,
				torso,
				CFrame.new(0, -1, torso.Size.Z / 2 + 0.2) * CFrame.Angles(math.rad(-8), 0, 0),
				{
					Name = "Cape",
					Size = Vector3.new(2.3, 3.6, 0.1),
					Color = color,
					Material = Enum.Material.Glass,
					Transparency = 0.35,
				}
			)
		end
	end,

	Angel = function(character, look, color)
		local torso = bodyPart(character, "UpperTorso")
		local head = bodyPart(character, "Head")
		if torso then
			for _, side in { -1, 1 } do
				attach(
					look,
					torso,
					CFrame.new(side * 1.6, 0.4, torso.Size.Z / 2 + 0.3)
						* CFrame.Angles(0, side * math.rad(-20), side * math.rad(15)),
					{
						Name = "Wing",
						Size = Vector3.new(2.8, 2.2, 0.15),
						Color = Color3.fromRGB(250, 250, 255),
					}
				)
			end
		end
		if head then
			local halo = attach(
				look,
				head,
				CFrame.new(0, head.Size.Y / 2 + 0.6, 0) * CFrame.Angles(0, 0, math.rad(90)),
				{
					Name = "Halo",
					Shape = Enum.PartType.Cylinder,
					Size = Vector3.new(0.12, 1.4, 1.4),
					Color = color,
					Material = Enum.Material.Neon,
				}
			)
			local light = Instance.new("PointLight")
			light.Color = color
			light.Range = 10
			light.Brightness = 2
			light.Parent = halo
		end
	end,

	Demon = function(character, look, color)
		local head = bodyPart(character, "Head")
		local lower = bodyPart(character, "LowerTorso")
		if head then
			for _, side in { -1, 1 } do
				attach(
					look,
					head,
					CFrame.new(side * head.Size.X * 0.32, head.Size.Y / 2 + 0.15, -0.1)
						* CFrame.Angles(math.rad(15), 0, side * math.rad(-30)),
					{
						Name = "Horn",
						Size = Vector3.new(0.25, 0.8, 0.25),
						Color = Color3.fromRGB(35, 20, 25),
					}
				)
			end
		end
		if lower then
			attach(
				look,
				lower,
				CFrame.new(0, -0.3, lower.Size.Z / 2 + 1.2)
					* CFrame.Angles(math.rad(-35), 0, 0)
					* CFrame.Angles(0, math.rad(90), 0),
				{
					Name = "Tail",
					Shape = Enum.PartType.Cylinder,
					Size = Vector3.new(2.4, 0.25, 0.25),
					Color = color,
				}
			)
		end
	end,
}

local function clear(character: Model)
	local old = character:FindFirstChild(LOOK_NAME)
	if old then
		old:Destroy()
	end
	for _, descendant in character:GetDescendants() do
		if descendant:GetAttribute("RaceLook") then
			descendant:Destroy()
		end
	end
end

function RaceLookService.apply(player: Player)
	local character = player.Character
	if not character then
		return
	end
	clear(character)
	local race = player:GetAttribute("Race")
	local builder = if type(race) == "string" then BUILDERS[race] else nil
	if not builder then
		return
	end
	local look = Instance.new("Model")
	look.Name = LOOK_NAME
	look.Parent = character
	builder(character, look, Theme.RACE_COLORS[race :: string] or Color3.new(1, 1, 1))
end

local function onCharacter(player: Player, character: Model)
	character:WaitForChild("HumanoidRootPart")
	-- รอชุด/หัวของผู้เล่นโหลดก่อน ไม่งั้นส่วนที่ติดไว้อาจหลุด
	if not player:HasAppearanceLoaded() then
		local loaded = false
		local connection = player.CharacterAppearanceLoaded:Connect(function()
			loaded = true
		end)
		local deadline = os.clock() + APPEARANCE_TIMEOUT
		while not loaded and os.clock() < deadline do
			task.wait(0.1)
		end
		connection:Disconnect()
	end
	if player.Character == character then
		RaceLookService.apply(player)
	end
end

function RaceLookService.Start()
	local function onPlayer(player: Player)
		player.CharacterAdded:Connect(function(character)
			onCharacter(player, character)
		end)
		player:GetAttributeChangedSignal("Race"):Connect(function()
			RaceLookService.apply(player)
		end)
		if player.Character then
			task.spawn(onCharacter, player, player.Character)
		end
	end
	Players.PlayerAdded:Connect(onPlayer)
	for _, player in Players:GetPlayers() do
		onPlayer(player)
	end
end

return RaceLookService
