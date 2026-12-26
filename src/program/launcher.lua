--- The C code of an executable: it makes a Lua state, and runs the main module in it.
const payload = require("sea.program.payload")
const support = require("sea.support")

const launcher = {}

const TEMPLATE = [[
@INCLUDES@#include <stdio.h>
#include "lauxlib.h"
#include "lualib.h"

@DECLARATIONS@

int traceback(lua_State* L) {
	const char* msg = lua_tostring(L, 1);
	if (msg == NULL) {
		/* error() ends a program which has said everything, so nothing is printed. */
		if (lua_isnoneornil(L, 1)) return 0;
		if (luaL_callmeta(L, 1, "__tostring")) msg = lua_tostring(L, -1);
		if (msg == NULL) msg = "(error object is not a string)";
	}

	luaL_traceback(L, L, msg, 1);
	return 1;
}

/* Registers the program's modules in a state: the ffi.load remap, then every module in
 * package.preload, without running the program. `whole` also runs a bundle chunk that registers
 * its modules when it runs, in the mode where it stops there. Returns nonzero with the error on
 * the stack when the remap fails. */
static int lde_register(lua_State* L, int whole) {
	if (@SHIM@) return 1;

	lua_getglobal(L, "package");
	lua_getfield(L, -1, "preload");

	@PRELOADS@

	@RUN_BUNDLE@
	(void)whole;
	lua_pop(L, 2);
	return 0;
}

/* The program's modules, for a state the program makes for itself -- a worker thread's: its
 * `require` finds what the program's does. Exported, so a library finds it in the process. */
#ifdef _WIN32
__declspec(dllexport)
#else
__attribute__((visibility("default")))
#endif
void lde_preload(lua_State* L) {
	@REGISTER@
	if (lde_register(L, 1) != 0) lua_pop(L, 1);
}

@ENTRY@ {
	@REGISTER@
	@STARTUP@

	lua_State* L = luaL_newstate();
	luaL_openlibs(L);

	if (lde_register(L, 0) != 0) {
		fprintf(stderr, "%s\n", lua_tostring(L, -1));
		return 1;
	}

	lua_createtable(L, argc, 0);
	for (int i = 0; i < argc; i++) {
		lua_pushstring(L, argv[i]);
		lua_rawseti(L, -2, i);
	}
	lua_setglobal(L, "arg");

	lua_getglobal(L, "package");
	lua_getfield(L, -1, "preload");
	lua_getfield(L, -1, @MAIN@);

	for (int i = 1; i < argc; i++) {
		lua_pushstring(L, argv[i]);
	}

	int base = lua_gettop(L) - (argc - 1);
	lua_pushcfunction(L, traceback);
	lua_insert(L, base);

	int code = 0;
	if (lua_pcall(L, argc - 1, 0, base) != LUA_OK) {
		const char* message = lua_tostring(L, -1);
		if (message != NULL) fprintf(stderr, "%s\n", message);
		code = 1;
	}

	/* Skip lua_close: the OS reclaims the Lua state at exit, and lua_close's
	 * GC teardown costs ~0.2ms on every run. Flush stdio explicitly: on
	 * desktop _exit bypasses the C runtime's atexit flushing, and on iOS the
	 * stdio forwarder threads must see the last bytes before the glue exits. */
	fflush(NULL);
	@EXIT@
}
]]

const RUN_BUNDLE = [[
if (whole) {
		lua_pushboolean(L, 1);
		lua_setglobal(L, @GLOBAL@);
		lua_getfield(L, -1, @MAIN@);
		if (lua_pcall(L, 0, 0, 0) != LUA_OK) lua_pop(L, 1);
		lua_pushnil(L);
		lua_setglobal(L, @GLOBAL@);
	}]]

const EXIT = [[
#ifndef _WIN32
	_exit(code);
#endif
	return code;]]

--- An executable is a process of its own, and exits from main. In an iOS app UIApplicationMain owns the main
--- thread, so the program runs in `lde_ios_run` on another one, and returns its exit code to the glue.
---@param program sea.Program
---@param isIosApp boolean?
---@return string
function launcher.emit(program, isIosApp)
	const parts = payload.emit(program, {})
	const main = support.cString(program.name)
	return support.fill(TEMPLATE, {
		INCLUDES = parts.includes,
		DECLARATIONS = parts.declarations,
		SHIM = parts.shim,
		PRELOADS = parts.preloads,
		RUN_BUNDLE = parts.isComplete and "" or support.fill(RUN_BUNDLE, {
			GLOBAL = support.cString(program.names.preloadGlobal),
			MAIN = main,
		}),
		REGISTER = parts.register,
		STARTUP = parts.startup,
		MAIN = main,
		ENTRY = isIosApp and "int lde_ios_run(int argc, char** argv)" or "int main(int argc, char** argv)",
		EXIT = isIosApp and "return code;" or EXIT,
	})
end

return launcher
