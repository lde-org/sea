--- The C code of a shared library: one exported C function per export, each pushing its arguments onto the Lua
--- stack and calling the Lua function which the program registered for it.
---
--- The classic Lua/C API is used instead of ffi callbacks: lua_pushvalue + lua_pcall is ~2x cheaper per call than
--- entering the VM through an ffi.cast callback, and an owned Lua string (lua_pushstring) is cheaper than the boxed
--- `const char*` cdata a callback would receive.
const exporttypes = require("sea.program.exporttypes")
const payload = require("sea.program.payload")
const source = require("sea.program.librarysource")
const support = require("sea.support")

const library = {}

---@class sea.Export
---@field name string # exported C symbol
---@field params string[] # canonical parameter types
---@field ret string # canonical return type ("void" for none)

const WRAPPER = [[
SEA_API @RESULT_TYPE@ @SYMBOL@(@PARAMETERS@) {
	lua_State* L = SEA_LIKELY(lde_L != NULL) ? lde_L : lde_boot();
	int top = lua_gettop(L);
	int errfunc = lde_prepare(L, @INDEX@, @ARGUMENT_COUNT@);
@PUSHES@
	lde_depth++;
	if (lua_pcall(L, @ARGUMENT_COUNT@, @RESULT_COUNT@, errfunc) != 0) lde_panic(L, "@SYMBOL@");
	lde_depth--;
@RESULT@
	lua_settop(L, top);
@RETURN@
}]]

---@param export sea.Export
---@param index integer # 0-based slot in lde_refs
---@param anchor string? # registry ref variable keeping a returned string alive
local function emitWrapper(export, index, anchor)
	const result = exporttypes.get(export.ret)
	---@type string[], string[]
	const parameters, pushes = {}, {}
	for position, typeName in ipairs(export.params) do
		const parameter = exporttypes.get(typeName)
		const argument = "a" .. (position - 1)
		if not parameter.push then error("the type '" .. typeName .. "' is only for results", 0) end
		parameters[position] = parameter.c .. " " .. argument
		pushes[position] = "\t" .. parameter.push:format(argument) .. ";"
	end

	local take = ""
	if anchor then
		-- The pointer stays valid while the string is referenced: until this export's next call.
		take = "\tconst char* r = lua_tostring(L, -1);\n\tlua_rawseti(L, LUA_REGISTRYINDEX, " .. anchor .. ");"
	elseif result.pull then
		take = "\t" .. result.c .. " r = " .. result.pull .. ";"
	end

	return support.fill(WRAPPER, {
		RESULT_TYPE = result.c,
		SYMBOL = export.name,
		PARAMETERS = #parameters > 0 and table.concat(parameters, ", ") or "void",
		INDEX = tostring(index),
		ARGUMENT_COUNT = tostring(#export.params),
		PUSHES = table.concat(pushes, "\n"),
		RESULT_COUNT = result.pull and "1" or "0",
		RESULT = take,
		RETURN = result.pull and "\treturn r;" or "",
	})
end

---@class sea.program.Exports
---@field names string # Entries of lde_export_names
---@field wrappers string
---@field helpers string # C functions and variables which the wrappers need
---@field prepare string # Statements which run once the state is there
---@field stack integer # Lua stack slots that a call may need

---@param exports sea.Export[]
---@return sea.program.Exports
local function emitExports(exports)
	local uses64, usesPointer, maxParams = false, false, 0
	---@type string[], string[], string[], string[]
	const helpers, prepare, wrappers, names = {}, {}, {}, {}
	for index, export in ipairs(exports) do
		for _, typeName in ipairs(export.params) do uses64 = uses64 or typeName == "i64" or typeName == "u64" end
		uses64 = uses64 or export.ret == "i64" or export.ret == "u64"
		usesPointer = usesPointer or export.ret == "ptr"
		maxParams = math.max(maxParams, #export.params)

		---@type string?
		local anchor
		if export.ret == "string" then
			anchor = "lde_anchor_" .. index
			helpers[#helpers + 1] = "static int " .. anchor .. ";"
			prepare[#prepare + 1] = "\tlua_pushboolean(L, 0);\n\t" .. anchor .. " = luaL_ref(L, LUA_REGISTRYINDEX);"
		end
		wrappers[index] = emitWrapper(export, index - 1, anchor)
		names[index] = "\t" .. support.cString(export.name) .. ","
	end

	if uses64 then
		helpers[#helpers + 1] = source.HELPERS_64
		prepare[#prepare + 1] = "\tif (luaL_loadstring(L, " .. support.cString(source.BOX_SOURCE) .. ") != 0) return 1;\n"
			.. "\tlua_call(L, 0, 1);\n"
			.. "\tlde_box_ref = luaL_ref(L, LUA_REGISTRYINDEX);"
	end
	if usesPointer then helpers[#helpers + 1] = source.HELPER_POINTER end
	return {
		names = table.concat(names, "\n"),
		wrappers = table.concat(wrappers, "\n\n"),
		helpers = table.concat(helpers, "\n"),
		prepare = table.concat(prepare, "\n"),
		stack = maxParams + 6,
	}
end

--- Two libraries in one host (two plugins) each resolve their native modules against their own LuaJIT, so they
--- must not share an extracted copy: its name depends on the code of the library.
---@param program sea.Program
---@return string
local function getSalt(program)
	---@type string[]
	const contents = { program.name, program.source or "" }
	for _, module in ipairs(program.modules or {}) do contents[#contents + 1] = module.code end
	-- Sorted: modules come in no fixed order, and a rebuild of the same code should reuse its files.
	table.sort(contents)
	return support.hash(table.concat(contents))
end

---@param program sea.Program
---@param exports sea.Export[]
---@return string
function library.emit(program, exports)
	if #exports == 0 then error("a shared library needs at least one export", 0) end
	const parts = payload.emit(program, { salt = getSalt(program), isLibrary = true })
	const functions = emitExports(exports)
	return support.fill(source.SOURCE, {
		INCLUDES = parts.includes,
		DECLARATIONS = parts.declarations,
		COUNT = tostring(#exports),
		HELPERS = functions.helpers,
		NAMES = functions.names,
		LABEL = program.names.label,
		REGISTER = parts.register,
		STARTUP = parts.startup,
		SHIM = parts.shim,
		EXPORTS = support.cString(program.names.exportsKey),
		PREPARE = functions.prepare,
		MAIN = support.cString(program.name),
		PRELOADS = parts.preloads,
		STACK = tostring(functions.stack),
		WRAPPERS = functions.wrappers,
	})
end

return library
