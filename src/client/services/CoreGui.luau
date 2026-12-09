--!strict

--[=[
	THE STOCK ROBLOX SCREENS, OFF.

	The backpack, the player list, the chat window, the health bar, the popup
	menu and the emote wheel. Every one of them is drawn by CoreGui, and every
	one of them is a second interface over this game's own:

	  * the backpack is an inventory for items this game does not have. The
	    weapons live on the number keys, and a hotbar that says "empty" beside
	    a working number row is the classic "is it broken?" moment;
	  * the player list is replaced by the roster on Tab, which has five
	    columns and the data CoreGui has never heard of;
	  * the chat is a box in the corner of a place that is not a social game,
	    and typing in it steals Tab, T, / and Enter from the controls;
	  * the health bar is empty because nothing deals damage.

	WHY IT RETRIES.

	`SetCoreGuiEnabled` throws while CoreGui is still initialising, and the
	first frame of a session is exactly when it has not. A single call at the
	top of a script is a coin flip -- the player list sometimes comes back for
	one session and not the next. So: a short retry loop, then a check, and a
	warning if the call never took, because "the backpack is still there" is a
	bug report that should not need a dump.

	WHY NOTHING IS RE-ENABLED.

	There is no screen in this project that wants a stock one. If that changes
	-- a shop, a proper chat -- it opens a screen of ours, and this file is the
	list of what we already replaced.
]=]

local StarterGui = game:GetService("StarterGui")

local CoreGui = {
	Name = "CoreGui",
	Dependencies = {} :: { string },
}

--[=[
	THE LIST, AND WHY EACH ONE.

	`Backpack` is the inventory and its mobile equivalent; `PlayerList` is the
	screen Tab replaced; `Chat` is the social box; `Health` is the empty bar;
	`PointsNotifications` is the "loading" toast nobody wants on a timed run;
	`EmotesMenu` is a wheel of gestures over a first-person camera.

	`PlayerList` is also turned off in `LeaderboardPanel`, and that duplication
	is deliberate: the two run at different times, and whichever is second is
	harmless. Belt and braces on a stock screen that steals a key.
]=]
CoreGui.ENTRIES = {
	{ "Backpack", Enum.CoreGuiType.Backpack },
	{ "PlayerList", Enum.CoreGuiType.PlayerList },
	{ "Chat", Enum.CoreGuiType.Chat },
	{ "Health", Enum.CoreGuiType.Health },
	{ "EmotesMenu", Enum.CoreGuiType.EmotesMenu },
}

local function applyOne(name: string, kind: Enum.CoreGuiType): boolean
	local ok, err = pcall(function()
		StarterGui:SetCoreGuiEnabled(kind, false)
	end)
	if not ok then
		warn(string.format("[godlike coregui] %s could not be hidden yet: %s", name, tostring(err)))
		return false
	end
	return true
end

function CoreGui.Start(_self: any, _manager: any)
	--[=[
		THE GUIS ARE HIDDEN ON A RETRY, NOT ONCE.

		`Enum.CoreGuiType.PointsNotifications` does not exist in every client
		build, so each entry is pcall'd and a failure is a warning rather than
		an error. A missing enum value must not take the whole hiding pass
		down with it.
	]=]
	for _, entry in CoreGui.ENTRIES do
		local name, kind = entry[1], entry[2]
		task.spawn(function()
			for _ = 1, 20 do
				if applyOne(name, kind) then
					return
				end
				task.wait(0.25)
			end
			warn(string.format("[godlike coregui] %s is still on after 5 s", name))
		end)
	end

	-- The editor mode's own camera and the topbar are separate services; the
	-- topbar is a UI, and it overlaps the roster's title.
	local ok = pcall(function()
		StarterGui:SetCore("TopbarEnabled", false)
	end)
	if not ok then
		-- Not fatal: some builds have no topbar to hide.
		print("[godlike coregui] no topbar to hide in this build")
	end
end

function CoreGui.Debug(_self: any, _manager: any): { [string]: any }
	local states = {}
	for _, entry in CoreGui.ENTRIES do
		local ok, enabled = pcall(function()
			return StarterGui:GetCoreGuiEnabled(entry[2])
		end)
		states[entry[1]] = if ok then tostring(enabled) else "unavailable"
	end
	return states
end

return CoreGui
