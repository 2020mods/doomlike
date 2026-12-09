--!strict

--[=[

	THE GUN IN THE HAND.

	Three things, and the small third one is the only one that touches the
	physics:

	  * the slot: which weapon is held, on the number keys;
	  * the view: a sprite at the bottom of the screen that bobs with the
	    player's speed, kicks on a click, and says what is held;
	  * the SPEED the weapon allows: `weaponMaxSpeed` in the movement core,
	    which is what makes holding a shotgun cost you the run.

	WHY A SPRITE AND NOT A VIEWPORT MODEL.

	The weapon config already decided this, in words, when the DOOM numbers
	went in: "a single `ImageLabel` per weapon, anchored bottom-centre; viewport
	frames are deliberately not used". A sprite is also the right answer for a
	place whose art is a grey box -- a 3D gun model would be the only detailed
	object in the world.

	WHY THE SPEED IS APPLIED HERE AND NOT IN THE MOVEMENT CORE.

	The core does not know what a weapon is; it knows `weaponMaxSpeed`, a cvar.
	Something has to write that cvar when the held weapon changes, and that
	something is the module that knows what is held. The core keeps the number
	it was given and applies it in PM_PlayerMove where it always did.

	WHAT IT DOES NOT DO: damage.

	There is nothing to shoot in this place. A click is a muzzle flash, a kick
	and a sound, and the reason to include it at all is that a weapon that
	does not respond to the trigger reads as broken UI. When there is something
	to shoot, this module gets a projectile and the slot table already has the
	weapon id.

]=]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local WeaponSlots = require(Shared:WaitForChild("config"):WaitForChild("WeaponSlots"))
local WeaponConfig = require(Shared:WaitForChild("config"):WaitForChild("WeaponConfig"))

local Loadout = {
	Name = "Loadout",
	Dependencies = { "Movement", "GameMode" },
}

local movement: any = nil
local gameMode: any = nil
local panel: any = nil

local held = WeaponSlots.DEFAULT
local heldId = ""
local kick = 0
local flashUntil = 0
local bobPhase = 0
local connection: RBXScriptConnection? = nil
local inputConnection: RBXScriptConnection? = nil

--- Write the held weapon's speed into the movement core's cvar.
local function applySpeed()
	local maxSpeed = WeaponSlots.maxSpeed(heldId)
	if maxSpeed and movement.controller() then
		movement.controller():SetWeaponMaxSpeed(maxSpeed)
	end
end

--- Set the held slot. Unknown numbers and the same slot do nothing.
---@param number number
function Loadout.select(number: number)
	local slot = WeaponSlots.byNumber(number)
	if not slot or slot.Id == heldId then
		return
	end
	heldId = slot.Id
	held = slot.Number
	applySpeed()
	if panel then
		panel:SetWeapon(slot, heldId)
		panel:Raise()
	end
end

function Loadout.held(): string
	return heldId
end

function Loadout.Init(_self: any, manager: any)
	movement = manager:get("Movement")
	gameMode = manager:get("GameMode")
	local first = WeaponSlots.byNumber(WeaponSlots.DEFAULT)
	held = WeaponSlots.DEFAULT
	heldId = if first then first.Id else "Fist"
end

function Loadout.Start(_self: any, manager: any)
	panel = manager:get("WeaponPanel").new()
	panel:SetWeapon(WeaponSlots.byNumber(held) :: any, heldId)
	applySpeed()

	inputConnection = UserInputService.InputBegan:Connect(function(input: InputObject, processed: boolean)
		if processed then
			return
		end
		if UserInputService:GetFocusedTextBox() ~= nil then
			return
		end
		if not gameMode.isPlaying(Players.LocalPlayer) then
			return
		end
		-- The slot keys, 1..5. Nothing else is bound here: R is the run, Tab is
		-- the roster, the tilde is the menu, and the digits were the only free
		-- row a player's left hand already sits on.
		local digit = Loadout.KEY_TO_SLOT[input.KeyCode]
		if digit then
			Loadout.select(digit)
			return
		end
		if input.UserInputType == Enum.UserInputType.MouseButton1 then
			Loadout.fire()
		end
	end)

	connection = RunService.RenderStepped:Connect(function(dt: number)
		if not panel then
			return
		end
		local playing = gameMode.isPlaying(Players.LocalPlayer)
		if not playing then
			panel:SetVisible(false)
			return
		end
		panel:SetVisible(true)

		local telemetry = movement.controller() and movement.controller():GetTelemetry()
		local speed = if telemetry then telemetry.HorizontalSpeed else 0
		local grounded = if telemetry then telemetry.IsGrounded else true

		-- Bob is driven by real speed, capped at run speed: a player standing
		-- still must not see the gun swaying, and a player in a bhop chain must
		-- see it move, because that is the only feedback that the chain is live.
		bobPhase += dt * WeaponConfig.View.BobFrequency * math.min(1, speed / 16)
		local bobX = math.sin(bobPhase) * WeaponConfig.View.BobAmplitudeX * math.min(1, speed / 16)
		local bobY = math.abs(math.cos(bobPhase)) * WeaponConfig.View.BobAmplitudeY * math.min(1, speed / 16)
		if not grounded then
			bobY = bobY * 0.35
		end

		kick = math.max(0, kick - dt * WeaponConfig.View.RecoilRecoveryPerSecond)
		local flashing = os.clock() < flashUntil
		panel:Render(bobX, bobY + kick, flashing)
	end)
end

--- The slot keys. Declared as a table rather than a chain of `if`s because
--- the roster tester reads this table to list the controls.
Loadout.KEY_TO_SLOT = {
	[Enum.KeyCode.One] = 1,
	[Enum.KeyCode.Two] = 2,
	[Enum.KeyCode.Three] = 3,
	[Enum.KeyCode.Four] = 4,
	[Enum.KeyCode.Five] = 5,
}

--- A click: kick, flash, and nothing else. There is no target.
function Loadout.fire()
	kick = WeaponConfig.View.RecoilKickY
	flashUntil = os.clock() + WeaponConfig.View.FlashDuration
	if panel then
		panel:Flash()
	end
end

function Loadout.Stop(_self: any, _manager: any)
	if connection then
		connection:Disconnect()
		connection = nil
	end
	if inputConnection then
		inputConnection:Disconnect()
		inputConnection = nil
	end
	if panel then
		panel:Destroy()
		panel = nil
	end
end

function Loadout.Debug(_self: any, _manager: any): { [string]: any }
	local slot = WeaponSlots.byNumber(held)
	return {
		slot = held,
		weapon = heldId,
		maxSpeed = if slot then slot.MaxSpeed else "-",
		panel = if panel then "ready" else "missing",
	}
end

return Loadout
