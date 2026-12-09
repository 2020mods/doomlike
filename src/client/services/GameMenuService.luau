--!strict

--[=[

	THE GAME MENU: ONE KEY, ONE PAGE, FIVE TABS.

	The tilde opens it and closes it. Inside, the tabs are SETTINGS, MAP,
	CONTROLS, ABOUT and LEAVE TO MENU. Escape closes it. Nothing else does --
	there is no X, no click-outside, and no second key that opens the same page.

	WHAT MOVED TO GET HERE.

	  * the settings were a modal on RIGHT SHIFT. Right Shift is now unbound:
	    it was chosen when the duck key had to share it, and the only reason
	    it was ever "the settings key" is that the key was free. It is not a
	    key anyone would look for.
	  * the map card was nowhere. It is now the second tab.
	  * the control list was the output window. It is now the third.

	WHY THE MENU IS ALLOWED IN THE LOBBY TOO.

	The main menu (the map list) is its own screen and is not this one. This
	page is the in-game menu: it answers "what am I playing", "how do I duck",
	"leave". In the lobby the player is looking at the map list instead, so the
	tilde is refused there rather than opening a page behind the map list --
	a menu you cannot see is a menu whose key looks broken.

	WHY THE SETTINGS PANEL IS CONSTRUCTED HERE, WITH THIS PAGE AS ITS PARENT.

	`SettingsPanel` owns the rows -- the cursor, the clamping, which value goes
	where. This service owns the session -- what a change means, what a press
	does. That split already existed for the modal; the only thing that changed
	is the parent frame the panel draws itself into.

]=]

local Players = game:GetService("Players")
local UserInputService = game:GetService("UserInputService")

local GameMenuService = {
	Name = "GameMenuService",
	Dependencies = { "GameMode", "GameMenu", "SettingsService", "MapService", "Run", "Speed", "MenuService" },
}

local menu: any = nil
local settings: any = nil
local gameMode: any = nil
local settingsService: any = nil
local mapService: any = nil
local run: any = nil
local speed: any = nil
--- Resolved in Init; leave-to-menu is one call to it, and it is declared.
GameMenuService.menuService = nil :: any
local connection: RBXScriptConnection? = nil

local function close()
	if menu then
		menu:Hide()
	end
end

local function open()
	if not menu then
		return
	end
	-- No map: there is nothing to configure, and the tilde would open a page
	-- behind the map list. Say nothing, do nothing -- the map list is already
	-- the right screen.
	if not gameMode.isPlaying(Players.LocalPlayer) then
		return
	end
	menu:RefreshMap(speed and speed.currentMap and speed.currentMap() or nil)
	menu:Show()
end

--[=[
	LEAVE TO MENU IS THREE THINGS, IN THIS ORDER.

	Stop the run, so the clock is not still counting behind the map list; stop
	the speedometer with it, or the next map opens with the last map's jumps on
	screen; and ask the menu service to show the map list -- which is also the
	thing that sets the mode, because two writers of "we are at the front door"
	is how they disagree.

	The menu service is looked up by name from the manager, and it is NOT a
	declared dependency: `MenuService` depends on `Run` and `Speed`, and this
	module depends on those too. Declaring it would put a cycle in the graph
	for one call that already has an owner.
]=]

local function leaveToMenu()
	local state = run and run.runState and run.runState()
	if not (state and state.Phase ~= "idle") then
		close()
		return
	end
	run.leave()
	if speed and speed.leave then
		speed.leave()
	end
	close()
	local menuService = GameMenuService.menuService
	if menuService and menuService.show then
		menuService.show()
	elseif gameMode then
		gameMode.set(Players.LocalPlayer, "Menu")
	end
end

function GameMenuService.Init(_self: any, manager: any)
	gameMode = manager:get("GameMode")
	settingsService = manager:get("SettingsService")
	mapService = manager:get("MapService")
	run = manager:get("Run")
	speed = manager:get("Speed")
	GameMenuService.menuService = manager:get("MenuService")
end

function GameMenuService.Start(_self: any, manager: any)
	menu = manager:get("GameMenu").new()

	--[=[
		THE SETTINGS TAB IS THE PANEL, EMBEDDED.

		It has to be constructed with the page frame, which only exists once the
		menu has been built -- so the order here is the dependency, stated in
		code rather than assumed.
	]=]
	settings = manager:get("SettingsPanel").new(menu:SettingsHost())
	settings:SetHandlers({
		OnAdjust = function(rowId: string, direction: number)
			if settingsService then
				settingsService.adjust(rowId, direction)
			end
		end,
		OnActivate = function(rowId: string)
			if settingsService then
				settingsService.activate(rowId)
			end
		end,
		OnClose = close,
	})
	menu:SetSettings(settings)
	-- Hand the same instance to the service that owns the values, so a change
	-- made here is applied there and a value saved there is drawn here.
	settingsService.attach(settings)

	-- The values the panel shows are the ones the settings service owns.
	if settingsService and settingsService.all then
		settings:SetValues(settingsService.all())
	end

	menu:SetHandlers({
		OnTab = function(id: string)
			if id == "Quit" then
				leaveToMenu()
			end
		end,
		OnClose = close,
		OnAdjust = function(rowId: string, direction: number)
			if settingsService then
				settingsService.adjust(rowId, direction)
			end
		end,
		OnActivate = function(rowId: string)
			if settingsService then
				settingsService.activate(rowId)
			end
		end,
	})

	connection = UserInputService.InputBegan:Connect(function(input: InputObject, processed: boolean)
		if processed then
			return
		end
		if UserInputService:GetFocusedTextBox() ~= nil then
			return
		end
		if input.KeyCode ~= Enum.KeyCode.Backquote then
			return
		end
		if menu:IsVisible() then
			close()
		else
			open()
		end
	end)
end

function GameMenuService.Stop(_self: any, _manager: any)
	if connection then
		connection:Disconnect()
		connection = nil
	end
	if settings then
		settings:Destroy()
		settings = nil
	end
	if menu then
		menu:Destroy()
		menu = nil
	end
end

function GameMenuService.isOpen(): boolean
	return menu ~= nil and menu:IsVisible()
end

function GameMenuService.show()
	open()
end

function GameMenuService.hide()
	close()
end

function GameMenuService.Debug(_self: any, _manager: any): { [string]: any }
	return {
		visible = menu ~= nil and menu:IsVisible(),
		tab = if menu then menu:Tab() else "-",
		settings = if settings then "ready" else "missing",
	}
end

return GameMenuService
