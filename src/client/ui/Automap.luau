--!strict

--[=[
	DOOM II-style vector Automap toggled with Backquote (` / ~).
	- Classic black background
	- Red lines for solid walls, yellow/gold lines for elevation changes (platforms/steps/ramps)
	- Classic white player arrow centered on screen, rotating with player yaw
	- Zoom with Mouse Wheel or +/- keys
]=]

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")

export type Automap = {
	SetOpen: (self: Automap, open: boolean) -> (),
	IsOpen: (self: Automap) -> boolean,
	Destroy: (self: Automap) -> (),
}

type Segment = {
	x1: number,
	z1: number,
	x2: number,
	z2: number,
	color: Color3,
}

type InternalAutomap = Automap & {
	_getRootPart: () -> BasePart?,
	_getYaw: () -> number,
	_gui: ScreenGui,
	_canvas: Frame,
	_arrowHolder: Frame,
	_segments: { Segment },
	_lineFrames: { Frame },
	_isOpen: boolean,
	_zoom: number, -- pixels per stud
	_connections: { RBXScriptConnection },
	_destroyed: boolean,
	_collectArenaSegments: (self: InternalAutomap) -> (),
	_ensureLinePool: (self: InternalAutomap, count: number) -> (),
	_render: (self: InternalAutomap) -> (),
}

--[=[
	THE REGISTRY IS THE ONLY WAY TO MAKE A GUI HERE.

	Every screen in this project claims its name first, so a GUI cannot be
	created twice. The failure this prevents: four modules each creating their
	own ScreenGui on every respawn, and the PlayerGui growing 5 -> 9 -> 13.
]=]
--[=[
	UiRegistry IS ADDRESSED BY PATH, NOT BY SIBLING LOOKUP.

	It was `require(script.Parent:WaitForChild("UiRegistry"))`, which is the
	pattern this whole reorganisation removes: the widget does not say "I need
	the UI registry", it says "the registry happens to be my sibling". Move the
	registry -- or hand this widget to a different folder -- and the require
	breaks in a way that looks like a missing file.

	Widgets are factories loaded by the initializer, not managed modules with
	Dependencies, so they cannot ask the manager. The absolute path is the next
	best thing: it is true from anywhere in the tree and it breaks loudly.
]=]
local Shared = game:GetService("ReplicatedStorage"):WaitForChild("Shared")
local UiRegistry = require(Shared:WaitForChild("core"):WaitForChild("UiRegistry"))
local UiTheme = require(Shared:WaitForChild("config"):WaitForChild("UiTheme"))

local Automap = {}
Automap.__index = Automap

--[=[
	THE OVERLAY IS A VGUI PANEL, AND IT READS LIKE THE RADAR IN THE REFERENCE.

	The DOOM II red-and-yellow palette was a different game's interface: red
	lines on a black wash, which is a level editor, not a HUD. GoldSrc's map
	overlay is a grey panel with the same bevel as every other screen, walls in
	ochre and the player in white -- the same two colours the HUD uses, which is
	what makes it read as part of the same machine.

	The black wash is kept, at the same opacity, because the map still has to be
	readable over whatever is behind it. It is the SHEET colour now rather than
	pure black, so the overlay and the Escape menu are visibly the same object.
]=]
local WALL_COLOR = UiTheme.color(UiTheme.Palette.HudOrange)
--[=[
	THE RADAR'S OWN PALETTE.

	GoldSrc's radar is a dark panel whose walls are near-black and whose
	elevation is a lighter weight -- not DOOM II's red and yellow. Walls stay
	the HUD ochre so the overlay reads as part of the same interface; the
	floor and steps are the scheme's dim green, which is the colour the
	reference's radar map is drawn in.
]=]
local FLOOR_COLOR = UiTheme.color({ 107, 143, 90 })
local PLAYER_ARROW_COLOR = UiTheme.color(UiTheme.Palette.InkBright)

local MIN_ZOOM = 2.0
local MAX_ZOOM = 14.0
local DEFAULT_ZOOM = 5.0

local function makeArrowSegment(parent: Frame, x1: number, y1: number, x2: number, y2: number)
	local dx = x2 - x1
	local dy = y2 - y1
	local len = math.sqrt(dx * dx + dy * dy)
	local midX = (x1 + x2) * 0.5
	local midY = (y1 + y2) * 0.5

	local line = Instance.new("Frame")
	line.AnchorPoint = Vector2.new(0.5, 0.5)
	line.Position = UDim2.new(0.5, midX, 0.5, midY)
	line.Size = UDim2.fromOffset(math.max(1, math.floor(len + 0.5)), 2)
	line.Rotation = math.deg(math.atan2(dy, dx))
	line.BackgroundColor3 = PLAYER_ARROW_COLOR
	line.BorderSizePixel = 0
	line.Parent = parent
end

function Automap.new(getRootPart: () -> BasePart?, getYaw: () -> number): Automap
	--[=[
		ONE AUTOMAP, NOT ONE PER RESPAWN.

		Claimed through the registry, which destroys any previous GUI with this
		name before returning. A respawn that re-runs this constructor replaces
		the old map instead of stacking a second one underneath it.
	]=]
	local playerGui, gui = UiRegistry.claim("Automap")
	assert(playerGui and gui, "Automap.new needs a PlayerGui")
	gui.DisplayOrder = 80
	gui.Enabled = false

	local backdrop = Instance.new("Frame")
	backdrop.Name = "Backdrop"
	backdrop.Size = UDim2.fromScale(1, 1)
	-- The radar sits over the world at the scoreboard's weight: dark, but the
	-- map behind it stays visible. `HudPanel` at its own alpha is that value.
	backdrop.BackgroundColor3 = UiTheme.color(UiTheme.Palette.HudPanel)
	backdrop.BackgroundTransparency = UiTheme.Palette.HudPanelAlpha
	backdrop.BorderSizePixel = 0
	-- On the canvas, so the arrow, the caption and the map's own offsets are
	-- all in the same design pixels.
	backdrop.Parent = UiRegistry.canvas(gui)

	local canvas = Instance.new("Frame")
	canvas.Name = "VectorCanvas"
	canvas.Size = UDim2.fromScale(1, 1)
	canvas.BackgroundTransparency = 1
	canvas.ClipsDescendants = true
	canvas.Parent = backdrop

	-- Classic DOOM II white player arrow (pointing up = -Z when yaw = 0).
	local arrowHolder = Instance.new("Frame")
	arrowHolder.Name = "PlayerArrow"
	arrowHolder.AnchorPoint = Vector2.new(0.5, 0.5)
	arrowHolder.Position = UDim2.fromScale(0.5, 0.5)
	arrowHolder.Size = UDim2.fromOffset(24, 24)
	arrowHolder.BackgroundTransparency = 1
	arrowHolder.ZIndex = 10
	arrowHolder.Parent = backdrop

	makeArrowSegment(arrowHolder, 0, -10, 0, 10) -- spine
	makeArrowSegment(arrowHolder, 0, -10, -6, -3) -- left head
	makeArrowSegment(arrowHolder, 0, -10, 6, -3) -- right head
	makeArrowSegment(arrowHolder, -4, 10, 0, 6) -- left fletching
	makeArrowSegment(arrowHolder, 4, 10, 0, 6) -- right fletching

	local title = Instance.new("TextLabel")
	title.Name = "MapTitle"
	title.AnchorPoint = Vector2.new(0, 1)
	title.Position = UDim2.new(0, UiTheme.HudMargin, 1, -(UiTheme.HudMargin + 2))
	title.Size = UDim2.fromOffset(420, 14)
	title.BackgroundTransparency = 1
	title.Font = UiTheme.font(UiTheme.HudFont)
	title.TextSize = UiTheme.HeaderTextSize
	title.TextColor3 = UiTheme.color(UiTheme.Palette.HudOrange)
	title.TextXAlignment = Enum.TextXAlignment.Left
	title.Text = "MAP01: PARKOUR TEST ARENA   [N] close   [scroll] zoom"
	title.ZIndex = 10
	title.Parent = backdrop

	local self = (
		setmetatable({
			_getRootPart = getRootPart,
			_getYaw = getYaw,
			_gui = gui,
			_canvas = canvas,
			_arrowHolder = arrowHolder,
			_segments = {},
			_lineFrames = {},
			_isOpen = false,
			_zoom = DEFAULT_ZOOM,
			_connections = {},
			_destroyed = false,
		}, Automap) :: any
	) :: InternalAutomap

	self:_collectArenaSegments()

	table.insert(
		self._connections,
		UserInputService.InputBegan:Connect(function(input: InputObject, gameProcessed: boolean)
			if gameProcessed or UserInputService:GetFocusedTextBox() ~= nil then
				return
			end

			--[=[
				N, NOT THE TILDE AND NOT M.

				The tilde became the game menu, so the automap needed a key of
				its own. M was the first choice and it is taken: `Movement`
				cycles the movement profile on M, and two screens on one key
				means one of them never opens. N is free, is next to M, is not a
				movement key, and no game has an opinion about it.
			]=]
			if input.KeyCode == Enum.KeyCode.N then
				self:SetOpen(not self._isOpen)
			elseif self._isOpen then
				if
					input.KeyCode == Enum.KeyCode.Equals
					or input.KeyCode == Enum.KeyCode.KeypadPlus
				then
					self._zoom = math.clamp(self._zoom * 1.2, MIN_ZOOM, MAX_ZOOM)
				elseif
					input.KeyCode == Enum.KeyCode.Minus
					or input.KeyCode == Enum.KeyCode.KeypadMinus
				then
					self._zoom = math.clamp(self._zoom / 1.2, MIN_ZOOM, MAX_ZOOM)
				end
			end
		end)
	)

	table.insert(
		self._connections,
		UserInputService.InputChanged:Connect(function(input: InputObject)
			if not self._isOpen then
				return
			end
			if input.UserInputType == Enum.UserInputType.MouseWheel then
				local factor = if input.Position.Z > 0 then 1.15 else (1 / 1.15)
				self._zoom = math.clamp(self._zoom * factor, MIN_ZOOM, MAX_ZOOM)
			end
		end)
	)

	table.insert(
		self._connections,
		RunService.RenderStepped:Connect(function()
			if self._isOpen then
				self:_render()
			end
		end)
	)

	return self
end

function Automap._collectArenaSegments(self: InternalAutomap)
	table.clear(self._segments)

	local arena = workspace:FindFirstChild("GodlikeMap")
	if not arena then
		return
	end

	for _, child in arena:GetDescendants() do
		if
			child:IsA("BasePart")
			and child.CanCollide
			and child.Name ~= "Floor"
			and child.Name ~= "MapSpawn"
		then
			local halfX = child.Size.X * 0.5
			local halfZ = child.Size.Z * 0.5
			local cf = child.CFrame

			local c1 = cf:PointToWorldSpace(Vector3.new(-halfX, 0, -halfZ))
			local c2 = cf:PointToWorldSpace(Vector3.new(halfX, 0, -halfZ))
			local c3 = cf:PointToWorldSpace(Vector3.new(halfX, 0, halfZ))
			local c4 = cf:PointToWorldSpace(Vector3.new(-halfX, 0, halfZ))

			-- Tall obstacles -> ochre walls; low steps/pads/ramps -> radar green.
			local color = if child.Size.Y >= 8 then WALL_COLOR else FLOOR_COLOR

			table.insert(
				self._segments,
				{ x1 = c1.X, z1 = c1.Z, x2 = c2.X, z2 = c2.Z, color = color }
			)
			table.insert(
				self._segments,
				{ x1 = c2.X, z1 = c2.Z, x2 = c3.X, z2 = c3.Z, color = color }
			)
			table.insert(
				self._segments,
				{ x1 = c3.X, z1 = c3.Z, x2 = c4.X, z2 = c4.Z, color = color }
			)
			table.insert(
				self._segments,
				{ x1 = c4.X, z1 = c4.Z, x2 = c1.X, z2 = c1.Z, color = color }
			)
		end
	end
end

function Automap._ensureLinePool(self: InternalAutomap, count: number)
	while #self._lineFrames < count do
		local line = Instance.new("Frame")
		line.AnchorPoint = Vector2.new(0.5, 0.5)
		line.BorderSizePixel = 0
		line.Visible = false
		line.Parent = self._canvas
		table.insert(self._lineFrames, line)
	end
end

function Automap._render(self: InternalAutomap)
	local rootPart = self._getRootPart()
	if not rootPart then
		return
	end

	if #self._segments == 0 then
		self:_collectArenaSegments()
	end

	local playerPos = rootPart.Position
	local yaw = self._getYaw()
	-- Roblox +yaw turns left (CCW); screen rotation +deg turns CW, so negate yaw.
	self._arrowHolder.Rotation = -math.deg(yaw)

	--[=[
		THE CENTRE IS HALF THE CANVAS, SAID AS A SCALE.

		This read `AbsoluteSize` and added half of it to every offset. That
		number is in window pixels and an offset is in design pixels, so on
		a scaled canvas the map's centre would be somewhere other than the
		arrow. `UDim2.new(0.5, x, 0.5, y)` is the same point with no size
		read at all, and it follows a resize on its own.
	]=]
	local centerX = 0
	local centerY = 0
	local zoom = self._zoom

	self:_ensureLinePool(#self._segments)

	for i, seg in self._segments do
		local line = self._lineFrames[i]
		local sx1 = centerX + (seg.x1 - playerPos.X) * zoom
		local sy1 = centerY + (seg.z1 - playerPos.Z) * zoom
		local sx2 = centerX + (seg.x2 - playerPos.X) * zoom
		local sy2 = centerY + (seg.z2 - playerPos.Z) * zoom

		local dx = sx2 - sx1
		local dy = sy2 - sy1
		local len = math.sqrt(dx * dx + dy * dy)

		if len < 1 then
			line.Visible = false
		else
			line.Visible = true
			line.Position = UDim2.new(0.5, (sx1 + sx2) * 0.5, 0.5, (sy1 + sy2) * 0.5)
			line.Size = UDim2.fromOffset(math.ceil(len), 2)
			line.Rotation = math.deg(math.atan2(dy, dx))
			line.BackgroundColor3 = seg.color
		end
	end

	for i = #self._segments + 1, #self._lineFrames do
		self._lineFrames[i].Visible = false
	end
end

function Automap.SetOpen(self: InternalAutomap, open: boolean)
	self._isOpen = open
	self._gui.Enabled = open
	if open then
		if #self._segments == 0 then
			self:_collectArenaSegments()
		end
		self:_render()
	end
end

function Automap.IsOpen(self: InternalAutomap): boolean
	return self._isOpen
end

function Automap.Destroy(self: InternalAutomap)
	if self._destroyed then
		return
	end
	self._destroyed = true

	for _, conn in self._connections do
		conn:Disconnect()
	end
	table.clear(self._connections)

	self._gui:Destroy()
end

return Automap
