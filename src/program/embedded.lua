--- Native libraries which could not be linked into a program. It carries them, writes them into the temporary
--- directory when it starts, and loads them from there.
const blob = require("sea.program.blob")
const ffishim = require("sea.program.ffishim")
const support = require("sea.support")

const embedded = {}

const TEMPORARY_DIRECTORY = [[
char lde_tmpdir[4096];
{
#ifdef _WIN32
	const char* lde_tmp_env = getenv("TEMP");
	if (!lde_tmp_env) lde_tmp_env = getenv("TMP");
	if (!lde_tmp_env) lde_tmp_env = "C:\\Windows\\Temp";
#else
	const char* lde_tmp_env = getenv("TMPDIR");
	if (!lde_tmp_env) lde_tmp_env = "/tmp";
#endif
	snprintf(lde_tmpdir, sizeof(lde_tmpdir), "%s", lde_tmp_env);
	size_t lde_tmp_len = strlen(lde_tmpdir);
	while (lde_tmp_len > 1 && (lde_tmpdir[lde_tmp_len-1] == '/' || lde_tmpdir[lde_tmp_len-1] == '\\')) {
		lde_tmpdir[--lde_tmp_len] = '\0';
	}
}
]]

const EXTRACT = [[
	{
		snprintf(@ID@LibraryPath, sizeof(@ID@LibraryPath), "%s/%s", lde_tmpdir, @FILE@);
		FILE* f = fopen(@ID@LibraryPath, "rb");
		if (f == NULL) {
			f = fopen(@ID@LibraryPath, "wb");
			if (f == NULL) { perror(@FAILURE@); return 1; }
			fwrite(@ID@_lib_start, 1, @ID@_lib_end - @ID@_lib_start, f);
			fclose(f);
		} else {
			fclose(f);
		}
	}]]

const PRELOAD = [[
	lua_pushstring(L, @ID@LibraryPath);
	lua_pushstring(L, @OPENER@);
	lua_pushcclosure(L, lde_loadlib_loader, 2);
	lua_setfield(L, -2, @NAME@);]]

const LOADER = [[
static int lde_loadlib_loader(lua_State* L) {
	const char* soPath = lua_tostring(L, lua_upvalueindex(1));
	const char* sym    = lua_tostring(L, lua_upvalueindex(2));
	lua_getglobal(L, "package");
	lua_getfield(L, -1, "loadlib");
	lua_pushstring(L, soPath);
	lua_pushstring(L, sym);
	if (lua_pcall(L, 2, 1, 0) != LUA_OK) {
		return luaL_error(L, "loadlib failed for %s: %s", soPath, lua_tostring(L, -1));
	}
	if (lua_type(L, -1) == LUA_TFUNCTION) {
		if (lua_pcall(L, 0, 1, 0) != LUA_OK) {
			return luaL_error(L, "init failed for %s: %s", soPath, lua_tostring(L, -1));
		}
	}
	return 1;
}
]]

--- A library may have several modules: `require("a.b")` also finds `luaopen_a_b` in a.so.
const ROOT_LOADER = [[
static const struct { const char* name; const char* path; } lde_roots[] = {
@ROOTS@
};

static int lde_root_file_loader(lua_State* L) {
	const char* name = luaL_checkstring(L, 1);
	const char* dot = strchr(name, '.');
	if (dot == NULL) return 0;
	for (size_t i = 0; i < sizeof(lde_roots) / sizeof(lde_roots[0]); i++) {
		if (strlen(lde_roots[i].name) != (size_t)(dot - name) || strncmp(lde_roots[i].name, name, (size_t)(dot - name)) != 0) continue;
		lua_getglobal(L, "package");
		lua_getfield(L, -1, "loadlib");
		lua_pushstring(L, lde_roots[i].path);
		lua_pushliteral(L, "luaopen_");
		luaL_gsub(L, name, ".", "_");
		lua_concat(L, 2);
		lua_call(L, 2, 1);
		return lua_type(L, -1) == LUA_TFUNCTION;
	}
	return 0;
}
]]

---@class sea.program.Embedded
---@field includes string
---@field declarations string
---@field startup string # Statements which run before the lua_State exists; `return 1` on failure
---@field preloads string # Statements; `package.preload` has to be at the top of the stack

--- The name of the file is made of its content, so it is written once and reused by later runs. `salt` is mixed
--- in, as the system loads one copy per path, and a native module which found its lua_* in one library's LuaJIT
--- must not be reused by another library.
---@param libraries sea.Library[]
---@param platform string
---@param label string
---@param salt string
---@param names sea.program.FfiName[] # Gets the names of the libraries.
---@return sea.program.Embedded
function embedded.emit(libraries, platform, label, salt, names)
	if #libraries == 0 then return { includes = "", declarations = "", startup = "", preloads = "" } end
	const extension = platform == "windows" and "dll" or "so"
	---@type string[], string[], string[]
	const declarations, startup, preloads = {}, { TEMPORARY_DIRECTORY }, {}
	const roots = {} ---@type string[]
	for _, library in ipairs(libraries) do
		const id = library.name:gsub("[^%w]", "_")
		const content = support.readFile(library.path)
		const file = ("%s-lib-%s-%s.%s"):format(label, library.name, support.hash(content .. salt), extension)
		ffishim.addNames(names, library.name, file)

		const values = {
			ID = id,
			FILE = support.cString(file),
			FAILURE = support.cString(label .. ": cannot write " .. library.name),
			OPENER = support.cString("luaopen_" .. library.name:gsub("[%.-]", "_")),
			NAME = support.cString(library.name),
		}
		declarations[#declarations + 1] = blob(id .. "_lib", support.writeShared(file, content))
		declarations[#declarations + 1] = ("static char %sLibraryPath[4096];"):format(id)
		startup[#startup + 1] = support.fill(EXTRACT, values)
		preloads[#preloads + 1] = support.fill(PRELOAD, values)
		roots[#roots + 1] = ("\t{ %s, %sLibraryPath },"):format(support.cString(library.name), id)
	end
	declarations[#declarations + 1] = LOADER
	declarations[#declarations + 1] = support.fill(ROOT_LOADER, { ROOTS = table.concat(roots, "\n") })
	preloads[#preloads + 1] = support.addLoader("lde_root_file_loader")
	return {
		includes = "#include <stdint.h>\n#include <string.h>\n#include <stdlib.h>\n",
		declarations = table.concat(declarations, "\n"),
		startup = table.concat(startup, "\n"),
		preloads = table.concat(preloads, "\n"),
	}
end

return embedded
