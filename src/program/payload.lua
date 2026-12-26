--- What every program carries: its Lua code, its native code, and the C which connects them. The launchers of the
--- executable (sea.program.launcher) and of the shared library (sea.program.library) put it together.
const code = require("sea.program.code")
const embedded = require("sea.program.embedded")
const ffishim = require("sea.program.ffishim")
const registry = require("sea.program.registry")
const support = require("sea.support")

--- A program as the launchers get it.
---@class sea.Program
---@field name string # The main module, which is also what errors show as the name of its file
---@field source string? # Lua source or bytecode
---@field modules sea.Module[]? # Instead of `source`
---@field libraries sea.Library[]
---@field link sea.NativeCode
---@field platform string
---@field names sea.Names

---@class sea.program.Payload
---@field includes string
---@field declarations string
---@field register string # A statement which has to run before the first lua_State is created
---@field startup string # Statements which run before the lua_State exists; `return 1` on failure
---@field shim string # An expression which is true if the `ffi.load` remap failed, with the error on the stack
---@field preloads string # Statements which register the modules; `package.preload` has to be at the top of the stack
---@field isComplete boolean # See sea.program.Code

--- An expression in C which installs the `ffi.load` remap, and is true if that failed. A chunk of its own rather
--- than a part of the program's, so that it works for source and bytecode.
---@param names sea.program.FfiName[]
---@return string
local function emitShim(names)
	const source = ffishim.getSource(names)
	if source == "" then return "0" end
	return ('luaL_loadbuffer(L, %s, %d, "@shim") != LUA_OK || lua_pcall(L, 0, 0, 0) != LUA_OK'):format(
		support.cString(source), #source)
end

const payload = { emitShim = emitShim }

---@param program sea.Program
---@param options { salt: string?, isLibrary: boolean? }
---@return sea.program.Payload
function payload.emit(program, options)
	---@type sea.program.FfiName[]
	const names = {}
	const libraries = embedded.emit(program.libraries, program.platform, program.names.label, options.salt or "", names)
	const native = registry.emit(program.link.artifacts, not options.isLibrary)
	registry.addFfiNames(names, program.link.artifacts)
	const lua = code.emit(program)

	return {
		includes = native.includes .. libraries.includes .. "#include <string.h>\n#include <stddef.h>\n"
			.. "#ifndef _WIN32\n#include <unistd.h>\n#endif\n",
		declarations = libraries.declarations .. "\n" .. native.declarations .. lua.declarations .. "\n",
		register = native.register,
		startup = libraries.startup,
		shim = emitShim(names),
		-- The later one wins, and `require` prefers Lua: ssl.lua may use what is in ssl.so.
		preloads = libraries.preloads .. "\n" .. native.preloads .. "\n\t" .. lua.preloads,
		isComplete = lua.isComplete,
	}
end

return payload
