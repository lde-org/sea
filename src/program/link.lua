--- The command line which compiles the C code of a program and links it with LuaJIT and its native code.
const fs = require("fs")
const process = require("process")

const luajit = require("sea.luajit")
const support = require("sea.support")

const link = {}

---@class sea.program.LinkOptions
---@field compiler string
---@field target sea.Target? # nil for a native build
---@field platform string
---@field luajitPath string
---@field native sea.NativeCode
---@field isShared boolean
---@field output string

--- Flags which let a plain clang link another system without gcc's runtime:
---
---  * `-fuse-ld=lld` — lld links any target (PE/COFF included) without needing target-specific binutils on PATH
---    (clang otherwise falls back to the host linker). Only added when lld is actually available.
---  * `--rtlib=compiler-rt --unwindlib=none` — clang's default runtime is gcc's libgcc (`-lgcc`/`-lgcc_eh`), which
---    fails unless the target's gcc runtime is installed AND detected ("cannot find -lgcc"). Use clang's own
---    runtime instead, when the target's builtins archive exists.
---@param args string[]
---@param compiler string
---@param target sea.Target
local function addCrossFlags(args, compiler, target)
	args[#args + 1] = "--target=" .. target.triple
	const lldCode, lld = process.exec("ld.lld", { "--version" })
	if lldCode == 0 and lld ~= "" then args[#args + 1] = "-fuse-ld=lld" end

	-- The clang of the NDK finds its own runtime. LuaJIT needs the unwinder of it.
	if target.libc == "android" then return end

	const builtinsCode, builtins = process.exec(compiler, {
		"--target=" .. target.triple,
		"--rtlib=compiler-rt",
		"-print-libgcc-file-name",
	})
	if builtinsCode == 0 and builtins and builtins ~= "" and fs.exists((builtins:gsub("%s+$", ""))) then
		args[#args + 1] = "--rtlib=compiler-rt"
		args[#args + 1] = "--unwindlib=none"
	end
end

--- Windows caps a command line near 32K, and a dependency with one object per source (curl, libgit2) exceeds that.
--- clang takes @file with one quoted argument per line, so the bulk moves there.
---@param args string[]
---@param native sea.NativeCode
---@param output string
---@return string? file # nil if it is not needed
local function writeResponseFile(args, native, output)
	const size = #table.concat(args, " ") + #table.concat(native.objects, " ") + #table.concat(native.libs, " ") + 256
	if size <= 30000 then return nil end
	---@type string[]
	const lines = {}
	for _, list in ipairs({ native.objects, native.libs }) do
		-- Forward slashes: response-file tokenization treats `\` as an escape.
		for _, item in ipairs(list) do lines[#lines + 1] = '"' .. item:gsub("\\", "/") .. '"' end
	end
	const file = output .. ".rsp"
	return fs.write(file, table.concat(lines, "\n") .. "\n") and file or nil
end

---@param args string[]
---@param libluajit string
---@param platform string
local function addLuajit(args, libluajit, platform)
	if platform ~= "windows" then
		args[#args + 1] = libluajit
		return
	end
	-- All of its object files, not just those the program itself references: symbols only ever called by C modules
	-- at runtime (e.g. luaJIT_profile_*) must be in the binary for --export-all-symbols to export them.
	support.append(args, { "-Wl,--whole-archive", libluajit, "-Wl,--no-whole-archive" })
end

--- What the finished file lets others find in it.
---@param args string[]
---@param platform string
---@param isShared boolean
local function addExportFlags(args, platform, isShared)
	const isElf = platform == "linux" or platform == "freebsd"
	if platform == "windows" then
		-- C code resolves symbols from the process image (GetModuleHandle(NULL) + GetProcAddress). PE has no
		-- ELF-style global symbol scope: an imported lua_* binds to its named DLL, never to this EXE, so
		-- exporting lua_* cannot interpose on a host Lua.
		args[#args + 1] = "-Wl,--export-all-symbols"
	elseif isShared then
		-- LuaJIT's API stays exported so code inside the library (lua-sys, bundled C modules) can look up its own
		-- LuaJIT by handle. A host loads the library locally, so those names never enter the host's lookups, and
		-- -Bsymbolic keeps a host's own lua_* from overriding the library's internal calls (a GMod or Lua 5.4 host
		-- has its own Lua).
		if isElf then args[#args + 1] = "-Wl,-Bsymbolic" end
	elseif isElf then
		-- Only the LuaJIT fork's registry, and the preload entry a worker thread's state uses to reach the
		-- program's bundled modules. lua-sys, dev modules and static FFI libraries resolve LuaJIT's API and their
		-- own symbols through `lde_sym`, so no lua_*/third-party name enters the process's global scope and a host
		-- Lua/curl loaded later binds to itself.
		args[#args + 1] = "-Wl,--export-dynamic-symbol=lde_sym"
		args[#args + 1] = "-Wl,--export-dynamic-symbol=lde_preload"
	else
		args[#args + 1] = "-Wl,-export_dynamic"
	end
end

--- The arguments of the compiler, which reads the C code from its standard input.
---@param options sea.program.LinkOptions
---@return string[] args
---@return string? responseFile # to be deleted afterwards
function link.getArguments(options)
	const platform, target, native = options.platform, options.target, options.native
	const registry, libluajit = luajit.getLibraries(options.luajitPath)
	const args = { "-I" .. options.luajitPath .. "/include", "-xc", "-", "-o", options.output, "-xnone" }

	if options.isShared then
		args[#args + 1] = "-shared"
		-- The glue runs on every exported call; the launcher is cold code and stays unoptimized.
		args[#args + 1] = "-O2"
		-- clang rejects -fPIC for Windows targets, where DLL code is position independent anyway.
		if platform ~= "windows" then args[#args + 1] = "-fPIC" end
	end
	if target and target.ios then
		-- ld64 comes with Xcode's clang, so the flags for lld and compiler-rt do not apply here.
		support.append(args, { "-target", target.triple, "-isysroot", require("sea.ios.xcode").getSysroot(target) })
	elseif target then
		addCrossFlags(args, options.compiler, target)
	end

	-- Object files are named on the link line and always included (no archive member is left out because only Lua
	-- code refers to it), so an FFI library's symbols are present for ffi.C.
	const responseFile = platform == "windows" and writeResponseFile(args, native, options.output) or nil
	if responseFile then
		args[#args + 1] = "@" .. responseFile
	else
		support.append(args, native.objects)
	end
	args[#args + 1] = registry
	addLuajit(args, libluajit, platform)
	-- What the native code itself needs (OpenSSL for curl/libgit2, a platform's system libs, ...).
	if not responseFile then support.append(args, native.libs) end

	if platform == "linux" then
		args[#args + 1] = "-lm"
		args[#args + 1] = "-ldl"
	elseif platform == "freebsd" then
		args[#args + 1] = "-lm" -- freebsd's dlopen is in libc
	end
	addExportFlags(args, platform, options.isShared)
	return args, responseFile
end

--- What to do about an error of the compiler, if it is a known one.
---@param message string
---@param target sea.Target?
---@return string? advice
function link.explain(message, target)
	if not target then return nil end
	if target.ios and (message:find("'UIKit/", 1, true) or message:find("'Foundation/", 1, true)) then
		return require("sea.ios.xcode").getMissingSdkAdvice(target)
	end
	-- A clang that still links libgcc (no compiler-rt builtins for the target) fails when the target's gcc runtime
	-- isn't installed or wasn't detected.
	if not message:find("cannot find -lgcc", 1, true) and not message:find("unable to find library -lgcc", 1, true) then
		return nil
	end
	if target.platform == "freebsd" then
		return "cross-compiling to FreeBSD needs a FreeBSD sysroot (the target's base system, e.g. installed from "
			.. "base.txz): set the option `compiler` to a clang wrapper that passes --sysroot=<sysroot> for '"
			.. target.triple .. "'."
	end
	return "the target's C runtime is missing: clang is linking libgcc (-lgcc), but no libgcc for '" .. target.triple
		.. "' was found. Install the target's gcc runtime (e.g. on Fedora: dnf install mingw64-gcc), or use a clang "
		.. "with compiler-rt builtins for the target (e.g. llvm-mingw)."
end

return link
