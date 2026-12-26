--- Web apps: a directory with the VM and the app's C code as WebAssembly, the
--- JavaScript which connects them to the browser, and the app's files.
---
--- The LuaJIT build for the web has all of it built already, except for the C
--- code of the app and the table with which the FFI finds C functions.
const fs = require("fs")
const path = require("path")

const support = require("sea.support")

const web = {}

---@class sea.WebAppOptions
---@field name string # the main module
---@field modules sea.Module[] # Lua source, with the main module among them
---@field title string? # default: the name
---@field dir string? # what `files` are relative to; default: the current directory
---@field files string[]? # files and directories the app opens at run time
---@field link sea.Link? # each artifact with the `path` of its WebAssembly object
---@field compiler string? # a clang for WebAssembly, with its wasm-ld beside it; only needed for native code
---@field output string? # default: a new directory in the temporary directory

--- The linker which belongs to a clang.
---@param compiler string
---@return string
function web.getLinker(compiler)
	const name = jit.os == "Windows" and "wasm-ld.exe" or "wasm-ld"
	if not compiler:find("[/\\]") then return name end
	return path.join(path.dirname(compiler), name)
end

--- Words of the app's source. A function whose name is not among them cannot be
--- called, and leaving it out lets the linker drop its code.
---@param files table<string, string>
---@return table<string, true>
local function collectNames(files)
	---@type table<string, true>
	const names = {}
	for file, content in pairs(files) do
		if not file:find("%.lua$") then goto continue end
		-- A declaration can give a function another name: `int f(int) __asm__("g")`.
		for name in content:gmatch("asm_*%s*%(%s*[\"']([%a_][%w_]*)[\"']") do names[name] = true end
		-- Declarations name everything a library has. They are the bodies of long
		-- strings given to cdef.
		const code = content:gsub("cdef%s*%(?%s*%[(=*)%[.-%]%1%]", "")
		for name in code:gmatch("[%a_][%w_]*") do names[name] = true end
		::continue::
	end
	return names
end

const FLAG_FR2 = 0x08

--- A module as the page loads it: compiled, since the browser would do that on every start, with a
--- compiler that is itself interpreted there. It keeps its lines and the name it has as a file.
---@param code string
---@param file string
---@return string
function web.compileModule(code, file)
	const chunk, err = loadstring(code, "@./" .. file)
	if not chunk then error(err, 0) end ---@cast chunk -nil
	const bytecode = string.dump(chunk)
	-- The VM for the web has frames of two slots. Not every LuaJIT which can run this does.
	return bit.band(bytecode:byte(5), FLAG_FR2) ~= 0 and bytecode or code
end

--- Libraries which are part of the C library, or which clang adds by itself.
const SYSTEM_LIBRARIES = {
	["-lm"] = true, ["-lc"] = true, ["-ldl"] = true, ["-lrt"] = true, ["-lpthread"] = true, ["-pthread"] = true,
	["-lstdc++"] = true, ["-lc++"] = true, ["-lc++abi"] = true, ["-lsupc++"] = true, ["-lunwind"] = true, ["-lgcc_s"] = true, ["-static"] = true,
}

---@param staging string
---@param dist string
---@param compiler string
---@param native sea.NativeCode
---@param names table<string, true>
---@param output string
local function link(staging, dist, compiler, native, names, output)
	const symbols = require("sea.web.symbols")
	const source, object = path.join(staging, "symbols.c"), path.join(staging, "symbols.o")
	fs.write(source, symbols.emit(symbols.collect(dist, native, names), native.artifacts))
	const failure = "web app compilation failed"
	support.run(compiler, { "--config=" .. path.join(dist, "clang.cfg"), "-O2", "-w", "-fno-builtin",
		"-I" .. path.join(dist, "include"), "-c", source, "-o", object }, nil, failure)

	const args = { "-o", output, object }
	support.append(args, native.objects)
	for _, lib in ipairs(native.libs) do
		if not SYSTEM_LIBRARIES[lib] then args[#args + 1] = lib end
	end
	for arg in support.readFile(path.join(dist, "link.txt")):gmatch("[^\r\n]+") do args[#args + 1] = arg end
	support.run(web.getLinker(compiler), args, { cwd = dist }, failure)
end

--- Path of a module in the app's directory, where `require` finds it.
---@param module sea.Module
---@return string
local function modulePath(module)
	const base = module.name:gsub("%.", "/")
	-- X/init.lua is found as "X" and as "X.init".
	return module.aliases and #module.aliases > 0 and base .. "/init.lua" or base .. ".lua"
end

---@param files table<string, string>
---@param dir string
---@param name string
local function addFiles(files, dir, name)
	const source = path.join(dir, name)
	if not fs.exists(source) then error("web: file not found: " .. source, 0) end
	if not fs.isdir(source) then
		files[(name:gsub("\\", "/"):gsub("^%./", ""))] = support.readFile(source)
		return
	end
	for entry in fs.readdir(source) do
		if entry.name:sub(1, 1) ~= "." then addFiles(files, dir, path.join(name, entry.name)) end
	end
end

--- The Lua files of the app, as source.
---@param options sea.WebAppOptions
---@param runtime string
---@return table<string, string>
local function collectModules(options, runtime)
	---@type table<string, string>
	const modules = {}
	---@type string?
	local main
	---@type string?
	local calledMain
	for _, module in ipairs(options.modules) do
		local file = modulePath(module)
		if module.name == "main" then
			-- The host starts main.lua, so `require("main")` finds that file first.
			file = "main/init.lua"
			calledMain = file
		end
		modules[file] = module.code
		if module.name == options.name then main = file end
	end
	if not main then error("the main module '" .. options.name .. "' is not among the modules", 0) end
	-- A tail call: with `require` in between, the app could not wait for the next frame.
	modules["main.lua"] = (calledMain and main ~= calledMain
			and ("if ... == \"main\" then return assert(loadfile(%q))(...) end\n"):format(calledMain) or "")
		.. ("local run, err = loadfile(%q)\nif not run then error(err, 0) end\nreturn run()\n"):format(main)
	-- Modules of the host. They are files of the app like all others.
	for _, name in ipairs({ "web.lua", "webgpu.lua" }) do
		modules[name] = support.readFile(path.join(runtime, name))
	end
	return modules
end

---@param builder sea.Builder
---@param options sea.WebAppOptions
---@param staging string
---@return string appDir
local function build(builder, options, staging)
	const target = builder:findTarget("web", "web")
	const dist = builder:findLuajit(target)
	const runtime = path.join(dist, "web")

	---@type table<string, string>
	const files = {}
	for _, name in ipairs(options.files or {}) do addFiles(files, options.dir or ".", name) end
	const modules = collectModules(options, runtime)
	for file, code in pairs(modules) do files[file] = web.compileModule(code, file) end

	const appDir = path.join(staging, "app")
	fs.mkdirAll(appDir)
	const native = support.nativeCode(options.link)
	const output = path.join(appDir, "app.wasm")
	if #native.objects > 0 then
		const compiler = options.compiler
			or error("web: native code needs the option `compiler`: a clang with the WebAssembly target", 0)
		link(staging, dist, compiler, native, collectNames(modules), output)
	else
		fs.copy(path.join(runtime, "app.wasm"), output)
	end
	fs.copy(path.join(runtime, "app.js"), path.join(appDir, "app.js"))

	const title = (options.title or options.name):gsub("&", "&amp;"):gsub("<", "&lt;")
	const page = support.readFile(path.join(runtime, "index.html")):gsub("@TITLE@", (title:gsub("%%", "%%%%")))
	fs.write(path.join(appDir, "index.html"), page)

	const bundle = path.join(staging, "bundle.tar.gz")
	const isSaved, err = require("archive").new(files):save(bundle)
	if not isSaved then error("could not write the app's files: " .. tostring(err), 0) end
	fs.move(bundle, path.join(appDir, "app.bundle"))
	return appDir
end

---@param builder sea.Builder
---@param options sea.WebAppOptions
---@return string output
function web.compile(builder, options)
	const staging = support.temporaryPath("sea-web")
	fs.mkdirAll(staging)
	const isBuilt, result = pcall(function()
		return support.deliver(build(builder, options, staging), options.output or support.temporaryPath("sea-app"))
	end)
	fs.rmdir(staging)
	if not isBuilt then error(result, 0) end
	return result
end

return web
