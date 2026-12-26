--- C code which makes native code linked into a program known to its Lua states: C modules through
--- `package.preload`, everything else through the symbol registry of the LuaJIT fork (lde_sym.h).
const ffishim = require("sea.program.ffishim")
const support = require("sea.support")

const registry = {}

--- C modules are registered in `package.preload` directly, so `require` reaches them without dlopen.
---@param artifacts sea.Artifact[]
---@return string declarations # `extern luaopen_*`
---@return string preloads # `package.preload` has to be at the top of the stack
local function emitModules(artifacts)
	---@type string[], string[]
	const declarations, preloads = {}, {}
	for _, artifact in ipairs(artifacts) do
		if artifact.module then
			declarations[#declarations + 1] = ("extern int %s(lua_State*);"):format(artifact.module)
			preloads[#preloads + 1] = ("\tlua_pushcfunction(L, %s);\n\tlua_setfield(L, -2, %s);"):format(
				artifact.module, support.cString(artifact.name))
		end
	end
	return table.concat(declarations, "\n"), table.concat(preloads, "\n")
end

--- A library may export a function which a header of the system or of Lua declares in another way. So it has a name of
--- its own in the C code, and only the linker sees the real one.
const LABEL = [[
#define LDE_TEXT_OF(token) #token
#define LDE_TEXT(token) LDE_TEXT_OF(token)
#define LDE_LABEL(name) __asm__(LDE_TEXT(__USER_LABEL_PREFIX__) name)]]

---@param name string
---@return string
local function getAlias(name) return "lde_symbol_" .. name end

---@param artifacts sea.Artifact[]
---@param declarations string[]
local function declareSymbols(artifacts, declarations)
	---@type table<string, "func" | "data">
	const kinds = {}
	---@type table<string, boolean>
	const modules = {}
	for _, artifact in ipairs(artifacts) do
		if artifact.module then modules[artifact.module] = true end
		for _, symbol in ipairs(artifact.symbols) do
			-- Several artifacts can export the same name; one declaration serves all tables, and a function
			-- declaration is the safe choice.
			if kinds[symbol.name] ~= "func" then kinds[symbol.name] = symbol.kind end
		end
	end

	---@type string[]
	const names = {}
	for name in pairs(kinds) do
		-- emitModules declares `luaopen_*` with a lua_State; a second extern here would conflict.
		if not modules[name] then names[#names + 1] = name end
	end
	table.sort(names)
	declarations[#declarations + 1] = LABEL
	const moduleNames = {} ---@type string[]
	for name in pairs(modules) do moduleNames[#moduleNames + 1] = name end
	table.sort(moduleNames)
	for _, name in ipairs(moduleNames) do declarations[#declarations + 1] = ("#define %s %s"):format(getAlias(name), name) end
	for _, name in ipairs(names) do
		declarations[#declarations + 1] = kinds[name] == "func"
			and ('extern void %s(void) LDE_LABEL("%s");'):format(getAlias(name), name)
			or ('extern char %s[] LDE_LABEL("%s");'):format(getAlias(name), name)
	end
end

-- A worker thread's Lua state loads the program's bundled modules through `lde_preload`. Registering it in the
-- same table `ffi.C` consults makes it reachable from a state that was not the one the program started in.
-- The declaration carries the export attribute of the definition: clang rejects a later definition that adds
-- `dllexport` to a function already declared without it.
const PRELOAD_DECLARATION = [[
#ifdef _WIN32
__declspec(dllexport)
#else
__attribute__((visibility("default")))
#endif
extern void lde_preload(lua_State*);]]
const PRELOAD_TABLE = [[
static const lde_sym_entry lde_preload_entries[] = {
	{ "lde_preload", (void *)lde_preload },
};
static lde_sym_table lde_preload_table = { lde_preload_entries, 1, NULL };]]

--- `ffi.C` consults the registry, so `ffi.load("lpeg")` resolves through the default handle, and a C module's
--- `luaopen_*` is reachable as `ffi.C.luaopen_*` as well. The function also points `lj_clib_resolver` at
--- `lde_sym`, so `ffi.C` finds LuaJIT's own API in an executable that exports no lua_* symbols.
---@param artifacts sea.Artifact[]
---@param hasPreload boolean # Whether the generated C defines `lde_preload`
---@return string
local function emitSymbols(artifacts, hasPreload)
	---@type string[], string[], string[]
	const declarations, tables, calls = {}, {}, {}
	declareSymbols(artifacts, declarations)
	for index, artifact in ipairs(artifacts) do
		if #artifact.symbols > 0 then
			const id = "lde_syms_" .. index
			---@type string[]
			const entries = {}
			for _, symbol in ipairs(artifact.symbols) do
				entries[#entries + 1] = ('\t{ "%s", (void *)%s },'):format(symbol.name, getAlias(symbol.name))
			end
			tables[#tables + 1] = ("static const lde_sym_entry %s_entries[] = {\n%s\n};\n"
				.. "static lde_sym_table %s_table = { %s_entries, %d, NULL };"):format(
				id, table.concat(entries, "\n"), id, id, #artifact.symbols)
			calls[#calls + 1] = ("\tlde_sym_register(&%s_table);"):format(id)
		end
	end
	if hasPreload then
		declarations[#declarations + 1] = PRELOAD_DECLARATION
		tables[#tables + 1] = PRELOAD_TABLE
		calls[#calls + 1] = "\tlde_sym_register(&lde_preload_table);"
	end

	return table.concat({
		table.concat(declarations, "\n"),
		table.concat(tables, "\n"),
		"static void lde_register_syms(void) {",
		"\tstatic int done;",
		"\tif (done) return;",
		"\tdone = 1;",
		"\tlj_clib_resolver = lde_sym;",
		table.concat(calls, "\n"),
		"}\n",
	}, "\n")
end

--- `require("a.b")` also finds `luaopen_a_b` in the library a, so everything that is linked is asked.
const ROOT_LOADER = [[
static int lde_root_loader(lua_State* L) {
	const char* name = luaL_checkstring(L, 1);
	if (strchr(name, '.') == NULL) return 0;
	lua_pushliteral(L, "luaopen_");
	luaL_gsub(L, name, ".", "_");
	lua_concat(L, 2);
	void* opener = lde_sym(lua_tostring(L, -1));
	if (opener == NULL) return 0;
	lua_pushcfunction(L, (lua_CFunction)opener);
	return 1;
}
]]

---@class sea.program.Registry
---@field includes string
---@field declarations string
---@field register string # A statement which has to run before the first lua_State is created
---@field preloads string # Statements; `package.preload` has to be at the top of the stack

---@param artifacts sea.Artifact[]
---@param hasPreload boolean # Whether the generated C defines `lde_preload` (a program, not a shared library)
---@return sea.program.Registry
function registry.emit(artifacts, hasPreload)
	const moduleDeclarations, preloads = emitModules(artifacts)
	const hasNative = #artifacts > 0
	return {
		includes = '#include <string.h>\n#include "lde_sym.h"\n',
		declarations = moduleDeclarations .. "\n" .. emitSymbols(artifacts, hasPreload) .. (hasNative and ROOT_LOADER or ""),
		register = "lde_register_syms();",
		preloads = preloads .. (hasNative and "\n" .. support.addLoader("lde_root_loader") or ""),
	}
end

---@param names sea.program.FfiName[]
---@param artifacts sea.Artifact[]
function registry.addFfiNames(names, artifacts)
	for _, artifact in ipairs(artifacts) do ffishim.addNames(names, artifact.name) end
end

return registry
