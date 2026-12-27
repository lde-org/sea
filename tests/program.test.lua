const test = require("lde-test")
const env = require("env")
const ffi = require("ffi")
const fs = require("fs")
const path = require("path")
const process = require("process")
const sea = require("sea")

const base = path.join(env.tmpdir(), "sea-program-tests")
fs.rmdir(base)
fs.mkdirAll(base)

-- Kept between runs, so that LuaJIT is downloaded once.
const builder = sea.new({ cacheDir = path.join(env.tmpdir(), "sea-tests-cache") })
const isWindows = jit.os == "Windows"

---@param file string
---@param args string[]?
---@return string stdout
---@return string stderr
---@return number? code
local function run(file, args)
	if not isWindows then fs.chmod(file, tonumber("755", 8)) end
	const code, stdout, stderr = process.exec(file, args or {})
	return (stdout or ""):gsub("\r", ""), stderr or "", code
end

---@param name string
local function programPath(name)
	return path.join(base, name .. (isWindows and ".exe" or ""))
end

test.it("program: an executable is made from Lua source, with nothing but a cache directory", function()
	const output = programPath("hello")
	const file, err = sea.new({ cacheDir = builder.cacheDir }):compile({
		name = "hello",
		source = 'print("hello " .. (...), arg[1], jit ~= nil)',
		output = output,
	})
	test.equal(file, output, err)
	const stdout, stderr, code = run(output, { "world" })
	test.equal(stdout, "hello world\tworld\ttrue\n", stderr)
	test.equal(code, 0)
end)

test.it("program: without `output` it is a new file", function()
	const first, err = builder:compile({ name = "one", source = "print(1)" })
	test.truthy(first, err) ---@cast first -nil
	const second = assert(builder:compile({ name = "two", source = "print(2)" }))
	test.truthy(first ~= second)
	fs.delete(first)
	fs.delete(second)
end)

test.it("program: an error of the program goes to stderr, with a traceback and exit code 1", function()
	const file = assert(builder:compile({ name = "fails", source = "local x = nil\nx()", output = programPath("fails") }))
	const _, stderr, code = run(file)
	test.equal(code, 1)
	test.includes(stderr, "fails:2:")
	test.includes(stderr, "stack traceback:")
end)

test.it("program: error() ends it without a word, and an object may say what it is", function()
	const file = programPath("quiet")
	const code = "error(({ quiet = nil, own = setmetatable({}, { __tostring = function() return 'my own' end }) })[...])"
	test.truthy(builder:compile({ name = "quiet", source = code, output = file }))
	const _, silence, failed = run(file, { "quiet" })
	test.equal(silence, "")
	test.equal(failed, 1)
	const _own, text = run(file, { "own" })
	test.includes(text, "my own")
end)

test.it("program: modules are found under all their names, and run once", function()
	const file, err = builder:compile({
		name = "app",
		modules = {
			{ name = "app", code = 'local lib = require("lib"); print(lib.name, require("lib.init").name, lib.count)' },
			{ name = "lib", aliases = { "lib.init" }, code = 'count = (count or 0) + 1; return { name = ..., count = count }' },
		},
		output = programPath("modules"),
	})
	test.truthy(file, err) ---@cast file -nil
	test.equal((run(file)), "lib\tlib.init\t1\n")
end)

test.it("program: whoever looks for a module gets it as it is, and can give it another environment", function()
	const file, err = builder:compile({
		name = "app",
		modules = {
			{ name = "app", code = 'local part = package.loaders[1]("part"); setfenv(part, { word = "given" }); print(part("part"), type(package.loaders[1]("none")), package.preload[1])' },
			{ name = "part", code = 'return word .. " " .. ...' },
		},
		output = programPath("looking"),
	})
	test.truthy(file, err) ---@cast file -nil
	test.equal((run(file)), "given part\tstring\tnil\n")
end)

test.it("program: a missing main module is an error", function()
	const file, err = builder:compile({ name = "app", modules = { { name = "other", code = "" } } })
	test.equal(file, nil)
	test.includes(tostring(err), "'app' is not among the modules")
end)

---@param name string
---@param code string
---@param args string[]
---@return string file
local function compileC(name, code, args)
	const source, output = path.join(base, name .. ".c"), path.join(base, name)
	fs.write(source, code)
	const command = { source, "-o", output }
	for _, arg in ipairs(args) do command[#command + 1] = arg end
	const exitCode, _, stderr = process.exec(builder:getCompiler(), command)
	test.equal(exitCode, 0, stderr)
	return output
end

const C_LIBRARY = [[
#ifdef _WIN32
__declspec(dllexport)
#endif
int seatest_double(int n) { return n * 2; }
]]
const USE_LIBRARY = [[
local ffi = require("ffi")
ffi.cdef("int seatest_double(int);")
print(ffi.load("native.double").seatest_double(21), ffi.load("double") == ffi.C)
]]

test.it("program: linked native code is found by ffi.load, without a file", function()
	const object = compileC("double.o", C_LIBRARY, { "-c", "-fPIC" })
	const file, err = builder:compile({
		name = "linked",
		source = USE_LIBRARY,
		link = {
			objects = { object },
			artifacts = { { name = "native.double", symbols = {
				-- The headers of Lua declare this one, too.
				{ name = "luaL_newstate", kind = "func" },
				{ name = "seatest_double", kind = "func" },
			} } },
		},
		output = programPath("linked"),
	})
	test.truthy(file, err) ---@cast file -nil
	const stdout, stderr = run(file)
	test.equal(stdout, "42\ttrue\n", stderr)
end)

const TWO_MODULES = [[
#include <lua.h>
#ifdef _WIN32
__declspec(dllexport)
#endif
int luaopen_two_first(lua_State* L) { lua_pushinteger(L, 1); return 1; }
#ifdef _WIN32
__declspec(dllexport)
#endif
int luaopen_two_second_part(lua_State* L) { lua_pushinteger(L, 2); return 1; }
]]

test.it("program: a library may have several modules, and a Lua module of the same name", function()
	const include = "-I" .. path.join(assert(builder:getLuajitPath()), "include")
	const main = 'print(require("two"), require("two.second.part"), pcall(require, "two.third") == false)'
	const modules = { { name = "main", code = main }, { name = "two", code = 'return "lua" .. require("two.first")' } }

	const object = compileC("two.o", TWO_MODULES, { "-c", "-fPIC", include })
	const linked, err = builder:compile({ name = "main", modules = modules, output = programPath("two-linked"), link = {
		objects = { object },
		artifacts = { { name = "two", symbols = { { name = "luaopen_two_first", kind = "func" }, { name = "luaopen_two_second_part", kind = "func" } } } },
	} })
	test.truthy(linked, err) ---@cast linked -nil
	const output, stderr = run(linked)
	test.equal(output, "lua1\t2\ttrue\n", stderr)

	if isWindows then return end
	const library = compileC("two.so", TWO_MODULES, { "-shared", "-fPIC", include, jit.os == "OSX" and "-undefined dynamic_lookup" or "-Wl,--unresolved-symbols=ignore-all",
		path.join(assert(builder:getLuajitPath()), "lib", "liblde_stub.a") })
	const carried, carryError = builder:compile({ name = "main", modules = modules, libraries = { { name = "two", path = library } },
		output = programPath("two-carried") })
	test.truthy(carried, carryError) ---@cast carried -nil
	const carriedOutput, carriedErrors = run(carried)
	test.equal(carriedOutput, "lua1\t2\ttrue\n", carriedErrors)
end)

test.it("program: a library which cannot be linked is carried along", function()
	const library = compileC("double.so", C_LIBRARY, { "-shared", isWindows and "-O2" or "-fPIC" })
	const file, err = builder:compile({
		name = "carried",
		source = USE_LIBRARY,
		libraries = { { name = "native.double", path = library } },
		output = programPath("carried"),
	})
	test.truthy(file, err) ---@cast file -nil
	fs.delete(library)
	const stdout, stderr = run(file)
	test.equal(stdout, "42\tfalse\n", stderr)
end)

test.it("program: a shared library exports the functions which its code registers", function()
	const extension = isWindows and ".dll" or jit.os == "OSX" and ".dylib" or ".so"
	const file, err = builder:compileShared({
		name = "adder",
		source = 'debug.getregistry()["sea.exports"].seatest_add = function(a, b) return a + b end',
		exports = { { name = "seatest_add", params = { "i32", "i32" }, ret = "i32" } },
		output = path.join(base, "adder" .. extension),
	})
	test.truthy(file, err) ---@cast file -nil
	ffi.cdef("int32_t seatest_add(int32_t a, int32_t b);")
	test.equal(ffi.load(file).seatest_add(40, 2), 42)
end)

test.it("program: a shared library needs exports of known types", function()
	const none, noneErr = builder:compileShared({ name = "none", source = "", exports = {} })
	test.equal(none, nil)
	test.includes(tostring(noneErr), "at least one export")
	const wrong, wrongErr = builder:compileShared({
		name = "wrong", source = "", exports = { { name = "f", params = { "table" }, ret = "void" } },
	})
	test.equal(wrong, nil)
	test.includes(tostring(wrongErr), "unknown type 'table'")
end)

test.it("program: what the compiler says is in the error", function()
	const file, err = builder:compile({ name = "app", source = "", link = { objects = { path.join(base, "missing.o") } } })
	test.equal(file, nil)
	test.includes(tostring(err), "Compilation failed: ")
	test.includes(tostring(err), "missing.o")
end)

test.it("program: a compiler which does not exist is an error", function()
	const file, err = builder:compile({ name = "app", source = "", compiler = "sea-no-such-compiler" })
	test.equal(file, nil)
	test.truthy(err)
end)
