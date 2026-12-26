--- Compiles libmain.so, which is all the native code of an Android app: the launcher, LuaJIT, the Lua code of the
--- program, and what the caller links into it.
const fs = require("fs")
const path = require("path")

const ffishim = require("sea.program.ffishim")
const luajit = require("sea.luajit")
const payload = require("sea.program.payload")
const registry = require("sea.program.registry")
const support = require("sea.support")
const tools = require("sea.android.tools")

const native = {}

const REGISTRATION = [[
@INCLUDES@
@DECLARATIONS@
/* Fills the symbol registry; called before any lua_State exists. */
static void lde_register_all(void) {
	@REGISTER@
}

/* Installs the ffi.load remap and the statically linked C modules in a state. */
static int lde_register(lua_State* L) {
	if (@SHIM@) return 1;
	lua_getglobal(L, "package");
	lua_getfield(L, -1, "preload");
@PRELOADS@
	lua_pop(L, 2);
	return 0;
}
]]

const BUNDLE_ASSEMBLY = [[
.globl lde_bundle_start
lde_bundle_start:
.incbin "bundle.lua"
.globl lde_bundle_end
lde_bundle_end:
]]

---@param names sea.Names
---@param artifacts sea.Artifact[]
---@return string
function native.emitLauncher(names, artifacts)
	---@type sea.program.FfiName[]
	const ffiNames = {}
	registry.addFfiNames(ffiNames, artifacts)
	const parts = registry.emit(artifacts, true)
	return support.fill(require("sea.android.launcher"), {
		REGISTRATION = support.fill(REGISTRATION, {
			INCLUDES = parts.includes,
			DECLARATIONS = parts.declarations,
			REGISTER = parts.register,
			SHIM = payload.emitShim(ffiNames),
			PRELOADS = parts.preloads,
		}),
		LABEL = names.label,
		APP_GLOBAL = names.androidAppGlobal,
		LIBRARY_DIR_GLOBAL = names.androidLibraryDirGlobal,
		PRELOAD_GLOBAL = names.preloadGlobal,
	})
end

---@param builder sea.Builder
---@param target sea.Target
---@param code sea.NativeCode
---@param source string # the Lua code
---@param stage string # an empty directory
---@return string libmain
function native.compile(builder, target, code, source, stage)
	const android = builder.android
	const compiler = tools.findCompiler(android, target)
	const glue = tools.findGlue(android)
	const glueSource = path.join(glue, "android_native_app_glue.c")
	if not fs.exists(glueSource) then error("android: missing " .. glueSource, 0) end
	const luajitPath = builder:findLuajit(target)
	const symbols, libluajit = luajit.getLibraries(luajitPath)

	fs.write(path.join(stage, "launcher.c"), native.emitLauncher(builder.names, code.artifacts))
	fs.write(path.join(stage, "bundle.lua"), source)
	fs.write(path.join(stage, "bundle.S"), BUNDLE_ASSEMBLY)

	const args = {
		"-shared", "-fPIC", "-O2",
		"-I" .. path.join(luajitPath, "include"),
		"-I" .. glue,
		"launcher.c", glueSource, "bundle.S",
	}
	-- Same order as the executable link: the native objects first, then LuaJIT, then the libraries those objects
	-- need.
	support.append(args, code.objects)
	support.append(args, { symbols, libluajit })
	support.append(args, code.libs)
	support.append(args, { "-landroid", "-llog", "-ldl", "-lm", "-Wl,-z,max-page-size=16384", "-Wl,-soname,libmain.so" })
	support.append(args, tools.getTargetFlags(android, compiler, target))
	support.append(args, android.cflags or {})
	support.append(args, android.ldflags or {})
	support.append(args, { "-o", "libmain.so" })
	support.run(compiler, args, { cwd = stage })
	return path.join(stage, "libmain.so")
end

return native
