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

/* `__index` of package.preload. It returns the module itself and no function which calls it: some programs look for a
 * module and give it another environment. */
static int lde_find_module(lua_State* L) {
	const char* name = lua_type(L, 2) == LUA_TSTRING ? lua_tostring(L, 2) : NULL;
	for (size_t i = 0; name && i < sizeof(lde_modules) / sizeof(lde_modules[0]); i++) {
		if (strcmp(name, lde_modules[i].name) == 0) {
			if (luaL_loadbuffer(L, (const char*)lde_bundle_start + lde_modules[i].off,
					lde_modules[i].len, lde_modules[i].chunkname) != LUA_OK) {
				return lua_error(L);
			}
			return 1;
		}
	}
	return 0;
}

/* With package.preload at the top of the stack. A native library which is there already gives way to a Lua module. */
static void lde_add_modules(lua_State* L) {
	for (size_t i = 0; i < sizeof(lde_modules) / sizeof(lde_modules[0]); i++) {
		lua_getfield(L, -1, lde_modules[i].name);
		int isTaken = !lua_isnil(L, -1);
		lua_pop(L, 1);
		if (isTaken) { lua_pushnil(L); lua_setfield(L, -2, lde_modules[i].name); }
	}
	lua_createtable(L, 0, 1);
	lua_pushcfunction(L, lde_find_module);
	lua_setfield(L, -2, "__index");
	lua_setmetatable(L, -2);
}
]]

--- All modules are in one blob. Only the main module is loaded at once, as it needs the
--- arguments. The others are loaded by the first `require`, so a program does not pay for what it does not use.
---@param label string
---@param main string
---@param modules sea.Module[]
---@return sea.program.Code
local function emitModules(label, main, modules)
	---@type string[], string[]
	const contents, entries = {}, {}
	---@type string?
	local mainPreload
	local offset = 0
	for _, module in ipairs(modules) do
		-- X/init.lua is both "X" and "X.init" through package.path. The code is there once, only the names are more.
		const names = { module.name }
		support.append(names, module.aliases or {})
		for _, name in ipairs(names) do
			entries[#entries + 1] = ("\t{ %s, %s, %d, %d },"):format(cString(name), cString("@" .. name), offset, #module.code)
		end
		if module.name == main then
			mainPreload = ("luaL_loadbuffer(L, (const char*)lde_bundle_start + %d, %d, %s); lua_setfield(L, -2, %s);")
				:format(offset, #module.code, cString("@" .. main), cString(main))
		end
		contents[#contents + 1] = module.code
		offset += #module.code
	end
	if not mainPreload then error("the main module '" .. main .. "' is not among the modules", 0) end

	return {
		declarations = emitBlob(label, table.concat(contents))
			.. support.fill(MODULE_LOADER, { MODULES = table.concat(entries, "\n") }),
		preloads = "lde_add_modules(L);\n\t" .. mainPreload,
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
