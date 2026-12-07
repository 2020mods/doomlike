--!strict

--[=[
	DEBUG COMMANDS.

	One command that answers the questions that keep coming up in play-tests:
	which modules are running, in what order, what does each one think its state
	is, and which dependencies did it ask for.

	WHY IT IS A MODULE AND NOT PRINTS IN EACH FILE.

	Debug output scattered through the code is only readable by the person who
	wrote it, and only while they remember where it is. This collects the same
	information from the manager's own graph plus each module's optional
	`Debug()`, so a module's state is declared next to the state it describes and
	appears in one block.

	THE COMMANDS ARE STRINGS BECAUSE THEY CROSS A KEYBOARD.

	`DebugMenu.run(manager, "graph")` is what a key binding calls. Keeping them as
	strings rather than functions means they can be listed, and means the Command
	Bar can drive the same entry point a player's key does -- two implementations
	of "print the graph" would drift.
]=]

local DebugMenu = {}

local COMMANDS = {
	{
		name = "graph",
		help = "every module and what it depends on, plus the init order",
	},
	{
		name = "state",
		help = "the manager's phase, module count, and any failures so far",
	},
	{
		name = "debug",
		help = "call every module's Debug() and print the merged result",
	},
	{
		name = "help",
		help = "this list",
	},
}

--- Every command, for a help screen or a test.
---@return { { name: string, help: string } }
function DebugMenu.commands(): { { name: string, help: string } }
	return COMMANDS
end

local function formatFailures(manager: any): string
	local failures = manager:failures()
	if #failures == 0 then
		return "  no failures"
	end
	local lines: { string } = {}
	for _, failure in failures do
		table.insert(lines, string.format("  [FAIL] %s (%s): %s", failure.name, failure.phase, failure.message))
	end
	return table.concat(lines, "\n")
end

--[=[
	RUN A COMMAND.

	Returns the text rather than printing it, so the caller decides where it
	goes: Output in the game, the Command Bar at a desk, a test assertion offline.
	A function that prints cannot be asserted on.
]=]
---@param manager any
---@param command string?
---@return string
function DebugMenu.run(manager: any, command: string?): string
	local name = command or "graph"

	if name == "graph" then
		return manager:graph() .. "\n\n" .. formatFailures(manager)
	elseif name == "state" then
		local lines = {
			string.format("[%s] state = %s", manager._context, manager:state()),
			string.format("  modules = %d", #manager:list()),
			string.format("  init = %.3f s, start = %.3f s", manager._initSeconds, manager._startSeconds),
			formatFailures(manager),
		}
		return table.concat(lines, "\n")
	elseif name == "debug" then
		return manager:debugAll()
	elseif name == "help" then
		local lines: { string } = { "[godlike] debug commands:" }
		for _, entry in COMMANDS do
			table.insert(lines, string.format("  %-8s %s", entry.name, entry.help))
		end
		table.insert(lines, "")
		table.insert(lines, "  run: DebugMenu.run(manager, \"graph\")")
		return table.concat(lines, "\n")
	end

	return string.format("[godlike] no debug command called %q. Try: help", name)
end

return DebugMenu
