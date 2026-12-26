--- The Lua code of a program, in the three kinds a caller can give it: source, bytecode, and a list of modules.
const blob = require("sea.program.blob")
const support = require("sea.support")

const code = {}

---@class sea.program.Code
---@field declarations string
---@field preloads string # Statements; `package.preload` has to be at the top of the stack
---@field isComplete boolean # Whether `preloads` registers every module, or only a chunk which registers the others when it runs

const cString = support.cString

--- Links the code into the program 1:1. Builds of unchanged code reuse the file.
---@param label string
---@param content string
---@return string
local function emitBlob(label, content)
	return blob("lde_bundle", support.writeShared(label .. "-bundle-" .. support.hash(content) .. ".bc", content))
end

---@param name string
---@param source string
---@return sea.program.Code
local function emitSource(name, source)
	return {
		declarations = "",
		preloads = ("luaL_loadbuffer(L, %s, %d, %s); lua_setfield(L, -2, %s);"):format(
			cString(source), #source, cString("@" .. name), cString(name)),
		isComplete = false,
	}
end

---@param label string
---@param name string
---@param bytecode string
---@return sea.program.Code
local function emitBytecode(label, name, bytecode)
	return {
		declarations = emitBlob(label, bytecode),
		preloads = ("luaL_loadbuffer(L, (const char*)lde_bundle_start, (size_t)(lde_bundle_end - lde_bundle_start), %s); lua_setfield(L, -2, %s);")
			:format(cString("@" .. name), cString(name)),
		isComplete = false,
	}
end

const MODULE_LOADER = [[
static const struct lde_module { const char* name; const char* chunkname; size_t off; size_t len; } lde_modules[] = {
@MODULES@
};

static int lde_module_loader(lua_State* L) {
	const char* name = lua_tostring(L, 1);
	for (size_t i = 0; i < sizeof(lde_modules) / sizeof(lde_modules[0]); i++) {
		if (strcmp(name, lde_modules[i].name) == 0) {
			if (luaL_loadbuffer(L, (const char*)lde_bundle_start + lde_modules[i].off,
					lde_modules[i].len, lde_modules[i].chunkname) != LUA_OK) {
				return lua_error(L);
			}
			lua_pushvalue(L, 1); /* modules may use (...) at the top level */
			lua_call(L, 1, 1);
			return 1;
		}
	}
	return luaL_error(L, "module '%s' not found in bundle", name);
}
]]

--- All modules are in one blob, with a loader for each. Only the main module is loaded at once, as it needs the
--- arguments. The others are loaded by the first `require`, so a program does not pay for what it does not use.
---@param label string
---@param main string
---@param modules sea.Module[]
---@return sea.program.Code
local function emitModules(label, main, modules)
	---@type string[], string[], string[]
	const contents, entries, preloads = {}, {}, {}
	---@type string?
	local mainPreload
	local offset = 0
	for _, module in ipairs(modules) do
		-- X/init.lua is both "X" and "X.init" through package.path. The code is there once, only the names are more.
		const names = { module.name }
		support.append(names, module.aliases or {})
		for _, name in ipairs(names) do
			entries[#entries + 1] = ("\t{ %s, %s, %d, %d },"):format(cString(name), cString("@" .. name), offset, #module.code)
			if name ~= main then
				preloads[#preloads + 1] = ("lua_pushstring(L, %s); lua_pushcfunction(L, lde_module_loader); lua_settable(L, -3);")
					:format(cString(name))
			end
		end
		if module.name == main then
			mainPreload = ("luaL_loadbuffer(L, (const char*)lde_bundle_start + %d, %d, %s); lua_setfield(L, -2, %s);")
				:format(offset, #module.code, cString("@" .. main), cString(main))
		end
		contents[#contents + 1] = module.code
		offset += #module.code
	end
	if not mainPreload then error("the main module '" .. main .. "' is not among the modules", 0) end

	preloads[#preloads + 1] = mainPreload
	return {
		declarations = emitBlob(label, table.concat(contents))
			.. support.fill(MODULE_LOADER, { MODULES = table.concat(entries, "\n") }),
		preloads = table.concat(preloads, "\n\t"),
		isComplete = true,
	}
end

---@param program sea.Program
---@return sea.program.Code
function code.emit(program)
	const label, name, source = program.names.label, program.name, program.source
	if program.modules then return emitModules(label, name, program.modules) end
	if not source then error("a program needs `source` or `modules`", 0) end ---@cast source -nil
	if source:sub(1, 3) == "\27LJ" then return emitBytecode(label, name, source) end
	return emitSource(name, source)
end

return code
