--- Makes programs with one set of settings, and keeps what it found out about this system.
const host = require("sea.host")
const support = require("sea.support")
const targets = require("sea.targets")

---@class sea.Download
---@field name string # what is downloaded, for people
---@field state "started" | "running" | "done" | "failed"
---@field received number? # bytes
---@field total number? # bytes, if the server says

--- What finished programs show, and what they give to their Lua code.
---@class sea.Names
---@field label string # What errors of a program start with, and its temporary files. Default: "sea"
---@field logSubsystem string # Of the log of an iOS app. Default: "sea"
---@field exportsKey string # Where the code of a shared library registers its exports: `debug.getregistry()[exportsKey][name] = fn`. Default: "sea.exports"
---@field preloadGlobal string # Global which is true while a chunk shall only register its modules, for the states of threads. Default: "SEA_PRELOAD_ONLY"
---@field androidAppGlobal string # Global with the `struct android_app*`. Default: "ANDROID_APP"
---@field androidLibraryDirGlobal string # Global with the directory of an Android app's native libraries. Default: "ANDROID_LIBRARY_DIR"

--- Every tool can be left out if it is on PATH.
---@class sea.AndroidOptions
---@field ndk string? # Default: the newest one in the SDK, or where Android Studio puts it
---@field sdk string? # The Android SDK, for its newest android.jar and NDK
---@field compiler string? # A clang to use instead of the NDK's
---@field glue string? # The directory of android_native_app_glue.c. Default: the NDK's
---@field jar string? # The android.jar to link against. Default: the newest of the SDK
---@field cflags string[]?
---@field ldflags string[]?
---@field package string? # Replaces the id of every app: an app given out in two places needs an id for each
---@field versionCode integer? # Replaces the version code of every app: a store takes each only once
---@field keystore string? # Default: Android's debug key. An App Bundle is left unsigned without one
---@field keystorePassword string?
---@field keyPassword string? # Default: the keystore's
---@field keyAlias string?
---@field aapt2 string?
---@field apksigner string?
---@field bundletool string? # The program, or its .jar
---@field jarsigner string?
---@field keytool string?
---@field zip string?
---@field zipalign string?

---@class sea.IosOptions
---@field signIdentity string? # For devices. Without one the app is left unsigned
---@field provisioningProfile string?

---@class sea.Options
---@field cacheDir string # where downloaded LuaJIT builds are kept
---@field maxAge number? # looks for a newer LuaJIT build when the one it has was not compared for so many seconds; default: never
---@field compiler string? # default: gcc or clang found on PATH
---@field onWarning fun(message: string)?
---@field onDownload fun(download: sea.Download)?
---@field android sea.AndroidOptions?
---@field ios sea.IosOptions?
---@field names { label: string?, logSubsystem: string?, exportsKey: string?, preloadGlobal: string?, androidAppGlobal: string?, androidLibraryDirGlobal: string? }?

---@class sea.Module
---@field name string # what `require` calls it
---@field code string # Lua source or bytecode
---@field aliases string[]? # other names for it

---@class sea.Library
---@field name string # name of the module, e.g. "image.stb"
---@field path string # the shared library

--- A native library whose objects are linked into the program.
---@class sea.Artifact
---@field name string # name of the module, also for `ffi.load`
---@field path string? # the library as a file; for the web, its WebAssembly object
---@field symbols { name: string, kind: "func" | "data" }[] # every export, sorted by name
---@field module string? # `luaopen_*` symbol when it is a C module

---@class sea.NativeCode
---@field objects string[] # object files, always included as a whole
---@field libs string[] # what they need (-l..., paths)
---@field artifacts sea.Artifact[] # what the objects make up; their exports are found by `ffi.C` and `require`

--- Native code which becomes part of the program.
---@class sea.Link
---@field objects string[]?
---@field libs string[]?
---@field artifacts sea.Artifact[]?

---@class sea.CompileOptions
---@field name string # the main module, which is also what errors show
---@field source string? # Lua source or bytecode of the main module
---@field modules sea.Module[]? # instead of `source`: all modules, with the main one among them
---@field libraries sea.Library[]? # native libraries which cannot be linked in: carried along, and loaded from a temporary file
---@field link sea.Link?
---@field target string? # name of a target; default: this system
---@field compiler string? # for this program only
---@field output string? # default: a new file in the temporary directory

---@class sea.SharedOptions: sea.CompileOptions
---@field exports sea.Export[]

---@class sea.Builder
---@field cacheDir string
---@field names sea.Names
---@field android sea.AndroidOptions
---@field ios sea.IosOptions
---@field private options sea.Options
---@field private hosts table<string, sea.Host>
---@field private machines table<string, string | false>
const Builder = {}
Builder.__index = Builder

--- Functions named `find...` raise their errors, for the code inside of sea. This is the edge where they become
--- `nil, message`.
---@generic T
---@param action fun(...): T
---@return T?
---@return string? err
local function attempt(action, ...)
	const isDone, result = pcall(action, ...)
	if isDone then return result end
	return nil, tostring(result)
end

---@param options sea.Options
---@return sea.Builder
function Builder.new(options)
	const names = options.names or {}
	return setmetatable({
		cacheDir = options.cacheDir,
		options = options,
		android = options.android or {},
		ios = options.ios or {},
		names = {
			label = names.label or "sea",
			logSubsystem = names.logSubsystem or "sea",
			exportsKey = names.exportsKey or "sea.exports",
			preloadGlobal = names.preloadGlobal or "SEA_PRELOAD_ONLY",
			androidAppGlobal = names.androidAppGlobal or "ANDROID_APP",
			androidLibraryDirGlobal = names.androidLibraryDirGlobal or "ANDROID_LIBRARY_DIR",
		},
		hosts = {},
		machines = {},
	}, Builder)
end

---@param message string
function Builder:warn(message)
	if self.options.onWarning then self.options.onWarning(message) end
end

--- What a compiler builds for by itself, asked once.
---@private
---@param compiler string
---@return string?
function Builder:findMachine(compiler)
	local machine = self.machines[compiler]
	if machine == nil then
		machine = host.getMachine(compiler) or false
		self.machines[compiler] = machine
	end
	return machine or nil
end

--- The compiler for programs of this system.
---@return string
function Builder:getCompiler()
	if self.options.compiler then return self.options.compiler end
	for _, name in ipairs({ "gcc", "clang" }) do
		if self:findMachine(name) then return name end
	end
	return "gcc"
end

---@param target sea.Target? # nil for this system
---@param compiler string? # one that the caller asks for
---@return string
function Builder:findCompiler(target, compiler)
	if compiler then return compiler end
	if target and target.android then return require("sea.android.tools").findCompiler(self.android, target) end
	if self.options.compiler or not target then return self:getCompiler() end
	return target.ios and require("sea.ios.xcode").getClang(target) or "clang"
end

---@param compiler string?
---@return sea.Host
function Builder:findHost(compiler)
	const key = compiler or ""
	local found = self.hosts[key]
	if not found then
		found = host.describe(|| -> self:findMachine(compiler or self:getCompiler()))
		self.hosts[key] = found
		if found.isGuessed then
			self:warn("could not detect the target of the compiler '" .. (compiler or self:getCompiler()) .. "', assuming gnu")
		end
	end
	return found
end

--- Raises for a target which cannot be built for here.
---@param name string?
---@param kind string? # what the caller makes, see `sea.Target.kind`
---@return sea.Target? target # nil if it is this system
function Builder:findTarget(name, kind)
	if not name then return nil end
	const target, err = targets.get(name)
	if not target then error(err, 0) end ---@cast target -nil
	const made = target.kind == "aab" and "apk" or target.kind
	if made ~= kind then
		const METHODS = { apk = "compileAndroid", app = "compileIos", web = "compileWeb" }
		error("'" .. name .. "' is not a target of this function. Use " .. (METHODS[made] or "compile or compileShared"), 0)
	end
	if target.ios then require("sea.ios.xcode").check(target) end
	if self:isHostTarget(target) then return nil end
	return target
end

---@param target sea.Target?
---@param compiler string?
---@return string dir
function Builder:findLuajit(target, compiler)
	return require("sea.luajit").getPath(self.cacheDir, target or self:findHost(compiler), target, self.options.onDownload, self.options.maxAge)
end

--- Starts the download of the LuaJIT build for a target, if it is missing. What needs it later waits for it.
---@param batch fetch.Batch
---@param target sea.Target? # nil for this system
function Builder:prefetchLuajit(batch, target)
	require("sea.luajit").prefetch(batch, self.cacheDir, target or self:findHost(), target)
end

--- Replaces the LuaJIT builds in the cache for which there is a newer one.
---@return string[] updated # their names
function Builder:updateLuajit()
	return require("sea.luajit").update(self.cacheDir, self.options.onDownload)
end

--- The directory of the LuaJIT build which programs for a target are linked with: `include`, `lib`, and for the web
--- `web` and `clang.cfg`. It is downloaded if it is missing.
---@param target sea.Target? # nil for this system
---@param compiler string? # tells which libc this system has
---@return string? dir
---@return string? err
function Builder:getLuajitPath(target, compiler)
	return attempt(self.findLuajit, self, target, compiler)
end

--- The platform which the programs of a compiler run on.
---@param compiler string? # default: the builder's
---@return sea.Host? host
---@return string? err
function Builder:getHostTarget(compiler)
	return attempt(self.findHost, self, compiler)
end

--- Whether programs for a target run here, so that they are not cross-compiled.
---@param target sea.Target
---@return boolean
function Builder:isHostTarget(target)
	if target.kind or target.ios then return false end
	const here = self:getHostTarget()
	return here ~= nil and target.platform == here.platform and target.arch == here.arch and target.libc == here.libc
end

--- What clang calls a target.
---@param target sea.Target? # nil for this system
---@param compiler string?
---@return string
function Builder:getTriple(target, compiler)
	return target and target.triple or self:findMachine(compiler or self:getCompiler()) or host.getTriple()
end

--- Whether this system can build for a target at all, to ask before other work is done.
---@param target sea.Target
---@return boolean? canBuild
---@return string? err
function Builder:checkTarget(target)
	if not target.ios then return true end
	return attempt(function()
		require("sea.ios.xcode").check(target)
		return true
	end)
end

--- The clang which can build native code for Android: the NDK's, as only that has the system's libraries.
---@param target sea.Target
---@return string? compiler
---@return string? err
function Builder:getAndroidCompiler(target)
	return attempt(require("sea.android.tools").findCompiler, self.android, target)
end

--- The clang of Xcode for an iOS target, and the SDK to give it as `-isysroot`.
---@param target sea.Target
---@return { compiler: string, sysroot: string }? toolchain
---@return string? err
function Builder:getIosToolchain(target)
	return attempt(function()
		const xcode = require("sea.ios.xcode")
		return { compiler = xcode.getClang(target), sysroot = xcode.getSysroot(target) }
	end)
end

--- Makes an executable.
---@param options sea.CompileOptions
---@return string? path
---@return string? err
function Builder:compile(options)
	return attempt(require("sea.program").compile, self, options)
end

--- Makes a shared library whose exported C functions call the Lua functions which its code registers, see
--- `sea.Names.exportsKey`. The first call to any export creates the Lua state and runs the main module.
---@param options sea.SharedOptions
---@return string? path
---@return string? err
function Builder:compileShared(options)
	return attempt(require("sea.program").compileShared, self, options)
end

--- Makes an APK, or an App Bundle for an `aab` target.
---@param options sea.AndroidAppOptions
---@return string? path
---@return string? err
function Builder:compileAndroid(options)
	return attempt(require("sea.android").compile, self, options)
end

--- Makes an iOS app, a directory. Only on macOS.
---@param options sea.IosAppOptions
---@return string? path
---@return string? err
function Builder:compileIos(options)
	return attempt(require("sea.ios").compile, self, options)
end

--- Makes a web app: a directory of static files.
---@param options sea.WebAppOptions
---@return string? path
---@return string? err
function Builder:compileWeb(options)
	return attempt(require("sea.web").compile, self, options)
end

return Builder
