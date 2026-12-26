--- The C code of a shared library around its exported functions. The Lua state is made by the first call to any of
--- them, which runs the main module. Exports register themselves while it runs, and are then pinned to stack slots
--- of the init frame (fast path) and to registry refs (re-entrant calls, see lde_depth).

const template = {}

template.SOURCE = [[
@INCLUDES@#include <stdint.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include "lauxlib.h"
#include "lualib.h"

#ifdef _WIN32
#define SEA_API __declspec(dllexport)
#else
#define SEA_API __attribute__((visibility("default")))
#endif
#define SEA_LIKELY(x) __builtin_expect(!!(x), 1)
/* lua_type() of a cdata in LuaJIT. */
#define SEA_TCDATA 10

	@DECLARATIONS@

static lua_State* lde_L;
static int lde_isBooted;
/* Exports currently running. At 0 the stack is the init frame, holding the
 * traceback at slot 1 and export i at slot 2 + i. Above 0 an export was
 * re-entered from Lua (Lua -> FFI -> C -> export): absolute indexes now point
 * into that Lua frame, so the slow path goes through registry refs. */
static int lde_depth;
static int lde_traceback_ref;
static int lde_refs[@COUNT@];
@HELPERS@

static const char* const lde_export_names[] = {
@NAMES@

};

static int lde_traceback(lua_State* L) {
	const char* msg = lua_tostring(L, 1);
	luaL_traceback(L, L, msg ? msg : "(error object is not a string)", 1);
	return 1;
}

/* Like a Rust panic crossing extern "C": a Lua error cannot unwind through the
 * caller's C frames, and returning a made-up value would hide the bug. */
__attribute__((noreturn)) static void lde_panic(lua_State* L, const char* name) {
	fprintf(stderr, "@LABEL@: panic in exported function '%s': %s\n", name, lua_tostring(L, -1));
	fflush(stderr);
	abort();
}

/* Pushes the error handler (when not already at slot 1) and the export's function; returns the handler index. */
static inline int lde_prepare(lua_State* L, int index, int nargs) {
	if (SEA_LIKELY(lde_depth == 0)) {
		lua_pushvalue(L, 2 + index);
		return 1;
	}
	lua_checkstack(L, nargs + 6);
	int errfunc = lua_gettop(L) + 1;
	lua_rawgeti(L, LUA_REGISTRYINDEX, lde_traceback_ref);
	lua_rawgeti(L, LUA_REGISTRYINDEX, lde_refs[index]);
	return errfunc;
}

static int lde_init(void) {
	@REGISTER@
	@STARTUP@

	lua_State* L = luaL_newstate();
	if (L == NULL) {
		fprintf(stderr, "@LABEL@: panic while initializing: could not create the Lua state\n");
		return 1;
	}
	luaL_openlibs(L);

	if (@SHIM@) {
		fprintf(stderr, "@LABEL@: panic while initializing: %s\n", lua_tostring(L, -1));
		return 1;
	}

	lua_settop(L, 0);
	lua_pushcfunction(L, lde_traceback);
	lde_traceback_ref = luaL_ref(L, LUA_REGISTRYINDEX);
	lua_pushcfunction(L, lde_traceback);

	lua_newtable(L);
	lua_setfield(L, LUA_REGISTRYINDEX, @EXPORTS@);
@PREPARE@

	lua_createtable(L, 0, 0);
	lua_pushstring(L, @MAIN@);
	lua_rawseti(L, -2, 0);
	lua_setglobal(L, "arg");

	lua_getglobal(L, "package");
	lua_getfield(L, -1, "preload");

	@PRELOADS@

	lua_getfield(L, -1, @MAIN@);
	if (lua_pcall(L, 0, 0, 1) != 0) {
		fprintf(stderr, "@LABEL@: panic while initializing: %s\n", lua_tostring(L, -1));
		return 1;
	}

	lua_settop(L, 1);
	for (int i = 0; i < @COUNT@; i++) lua_pushnil(L);
	lua_getfield(L, LUA_REGISTRYINDEX, @EXPORTS@);
	for (int i = 0; i < @COUNT@; i++) {
		lua_getfield(L, -1, lde_export_names[i]);
		if (lua_type(L, -1) != LUA_TFUNCTION) {
			fprintf(stderr, "@LABEL@: panic while initializing: export '%s' was never registered: the module defining it must be required by the entry point\n", lde_export_names[i]);
			return 1;
		}
		lua_pushvalue(L, -1);
		lde_refs[i] = luaL_ref(L, LUA_REGISTRYINDEX);
		lua_replace(L, 2 + i);
	}
	lua_pop(L, 1);
	/* Room for the fast path: function, arguments and the 64-bit boxing call. */
	lua_checkstack(L, @STACK@);

	lde_L = L;
	return 0;
}

/* Runs once, on the first call to any export. */
static lua_State* lde_boot(void) {
	if (lde_isBooted) {
		fprintf(stderr, "@LABEL@: panic: an exported function was called while the library was still initializing\n");
		fflush(stderr);
		abort();
	}
	lde_isBooted = 1;
	if (lde_init() != 0) {
		fflush(stderr);
		abort();
	}
	return lde_L;
}

@WRAPPERS@
]]

-- Turns the (hi, lo) halves of a 64-bit integer outside +-2^53 into an exact int64_t/uint64_t cdata.
template.BOX_SOURCE = [[
local ffi = require("ffi")
local u64 = ffi.typeof("uint64_t")
local i64 = ffi.typeof("int64_t")
return function(hi, lo, isSigned)
	local v = u64(hi) * 4294967296 + lo
	if isSigned then return i64(v) end
	return v
end]]

template.HELPERS_64 = [[
static int lde_box_ref;

static void lde_push_box(lua_State* L, uint64_t v, int isSigned) {
	lua_rawgeti(L, LUA_REGISTRYINDEX, lde_box_ref);
	lua_pushnumber(L, (lua_Number)(uint32_t)(v >> 32));
	lua_pushnumber(L, (lua_Number)(uint32_t)v);
	lua_pushboolean(L, isSigned);
	lua_call(L, 3, 1);
}

static void lde_push_u64(lua_State* L, uint64_t v) {
	if (v <= (UINT64_C(1) << 53)) lua_pushnumber(L, (lua_Number)v);
	else lde_push_box(L, v, 0);
}

static void lde_push_i64(lua_State* L, int64_t v) {
	if (v >= -(INT64_C(1) << 53) && v <= (INT64_C(1) << 53)) lua_pushnumber(L, (lua_Number)v);
	else lde_push_box(L, (uint64_t)v, 1);
}

/* A 64-bit integer cdata's payload is the integer itself. */
static int64_t lde_to_i64(lua_State* L, int idx) {
	if (lua_type(L, idx) == SEA_TCDATA) return *(const int64_t*)lua_topointer(L, idx);
	return (int64_t)lua_tonumber(L, idx);
}

static uint64_t lde_to_u64(lua_State* L, int idx) {
	if (lua_type(L, idx) == SEA_TCDATA) return *(const uint64_t*)lua_topointer(L, idx);
	lua_Number n = lua_tonumber(L, idx);
	return n < 0 ? (uint64_t)(int64_t)n : (uint64_t)n;
}
]]

template.HELPER_POINTER = [[
/* A pointer cdata's payload is the pointer; lua_topointer returns the payload address. */
static void* lde_to_ptr(lua_State* L, int idx) {
	int t = lua_type(L, idx);
	if (t == LUA_TLIGHTUSERDATA) return lua_touserdata(L, idx);
	if (t == SEA_TCDATA) return *(void* const*)lua_topointer(L, idx);
	return NULL;
}
]]

return template
