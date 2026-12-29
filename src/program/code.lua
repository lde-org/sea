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

static const struct lde_module* lde_search_module(const char* name) {
	size_t low = 0, high = sizeof(lde_modules) / sizeof(lde_modules[0]);
	while (low < high) {
		size_t middle = low + (high - low) / 2;
		int order = strcmp(name, lde_modules[middle].name);
		if (order == 0) return &lde_modules[middle];
		if (order < 0) high = middle; else low = middle + 1;
	}
	return NULL;
}

/* `__index` of package.preload. It returns the module itself and no function which calls it: some programs look for a
 * module and give it another environment. */
static int lde_find_module(lua_State* L) {
	const struct lde_module* module = lua_type(L, 2) == LUA_TSTRING ? lde_search_module(lua_tostring(L, 2)) : NULL;
	if (module == NULL) return 0;
	if (luaL_loadbuffer(L, (const char*)lde_bundle_start + module->off, module->len, module->chunkname) != LUA_OK) {
		return lua_error(L);
	}
	return 1;
}

/* With package.preload at the top of the stack. A native library which is there already gives way to a Lua module. There
 * are few of them, so they are looked up among the modules and not the other way round. */
static void lde_add_modules(lua_State* L) {
	lua_pushnil(L);
	while (lua_next(L, -2) != 0) {
		lua_pop(L, 1);
		if (lua_type(L, -1) != LUA_TSTRING || lde_search_module(lua_tostring(L, -1)) == NULL) continue;
		lua_pushvalue(L, -1);
		lua_pushnil(L);
		lua_settable(L, -4);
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
	const contents = {} ---@type string[]
	const entries, isNamed = {}, {} ---@type { name: string, text: string }[], table<string, true>
	---@type string?
	local mainPreload
	local offset = 0
	for _, module in ipairs(modules) do
		-- X/init.lua is both "X" and "X.init" through package.path. The code is there once, only the names are more.
		const names = { module.name }
		support.append(names, module.aliases or {})
		for _, name in ipairs(names) do
			-- The first one with a name wins.
			if not isNamed[name] then
				const text = ("\t{ %s, %s, %d, %d },"):format(cString(name), cString("@" .. name), offset, #module.code)
				entries[#entries + 1] = { name = name, text = text }
			end
			isNamed[name] = true
		end
		if module.name == main then
			mainPreload = ("luaL_loadbuffer(L, (const char*)lde_bundle_start + %d, %d, %s); lua_setfield(L, -2, %s);")
				:format(offset, #module.code, cString("@" .. main), cString(main))
		end
		contents[#contents + 1] = module.code
		offset += #module.code
	end
	if not mainPreload then error("the main module '" .. main .. "' is not among the modules", 0) end

	-- In the order of strcmp, which is how LuaJIT compares strings.
	table.sort(entries, |one, other| -> one.name < other.name)
	const lines = {} ---@type string[]
	for index, entry in ipairs(entries) do lines[index] = entry.text end
	return {
		declarations = emitBlob(label, table.concat(contents))
			.. support.fill(MODULE_LOADER, { MODULES = table.concat(lines, "\n") }),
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
