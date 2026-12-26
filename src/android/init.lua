--- Android apps: a NativeActivity which runs the Lua code, as an APK or an App Bundle.
const fs = require("fs")
const path = require("path")

const libraries = require("sea.android.libraries")
const native = require("sea.android.native")
const packaging = require("sea.android.package")
const support = require("sea.support")

const android = {}

---@class sea.AndroidService
---@field name string # a class in `dex`
---@field foregroundServiceType string?

---@class sea.AndroidProvider
---@field name string # a class in `dex`
---@field authority string # comes after the id of the app
---@field exported boolean?
---@field grantUriPermissions boolean?
---@field permission string?
---@field actions string[]?

---@class sea.AndroidAppOptions
---@field name string
---@field source string # Lua source or bytecode
---@field target string # name of an `-apk` or `-aab` target
---@field packageName string # id of the app, e.g. "dev.example.app"
---@field label string? # default: the name
---@field versionName string?
---@field versionCode integer?
---@field icon string? # a PNG shown in the launcher
---@field fullscreen boolean? # hide the status bar
---@field permissions string[]? # `uses-permission` names
---@field dex string? # a prebuilt classes.dex with the app's Java code
---@field services sea.AndroidService[]?
---@field providers sea.AndroidProvider[]?
---@field link sea.Link?
---@field libraries sea.Library[]? # native libraries which cannot be linked in: shipped as files, for `require` and `ffi.load`
---@field extraLibraries string[]? # shared libraries shipped under their own file name, for the system's loader
---@field output string? # default: a new file in the temporary directory

---@class sea.android.Identity
---@field packageName string
---@field versionCode integer
---@field versionName string

---@param builder sea.Builder
---@param options sea.AndroidAppOptions
---@return sea.android.Identity
local function getIdentity(builder, options)
	const packageName = builder.android.package or options.packageName
	if not packageName then error("android: an app needs an id: set `packageName`", 0) end
	return {
		packageName = packageName,
		versionCode = builder.android.versionCode or options.versionCode or 1,
		versionName = options.versionName or "0.1.0",
	}
end

--- Puts what belongs into the app beside its manifest and resources into `stage`.
---@param options sea.AndroidAppOptions
---@param target sea.Target
---@param modules sea.Library[]
---@param libmain string
---@param stage string
---@return string[] entries
local function collectEntries(options, target, modules, libmain, stage)
	const libDir = path.join(stage, "lib", target.abi or "arm64-v8a")
	fs.mkdirAll(libDir)
	fs.copy(libmain, path.join(libDir, "libmain.so"))
	-- A text engine, a codec: these are loaded by the platform's own loader, so they have to be in the app's native
	-- library directory. Each keeps its file name, which is the SONAME the loader looks for.
	for _, library in ipairs(options.extraLibraries or {}) do
		if not fs.exists(library) then error("android: extra library not found: " .. library, 0) end
		libraries.check(library, target)
		fs.copy(library, path.join(libDir, path.basename(library)))
	end
	for _, module in ipairs(modules) do
		fs.copy(module.path, path.join(libDir, libraries.getFileName(module.name)))
	end
	if not options.dex then return { "lib" } end

	-- At the root, where the platform's class loader reads it: services named in the manifest are started from there.
	if not fs.exists(options.dex) then error("android: dex not found: " .. options.dex, 0) end
	fs.copy(options.dex, path.join(stage, "classes.dex"))
	return { "lib", "classes.dex" }
end

---@param builder sea.Builder
---@param options sea.AndroidAppOptions
---@param target sea.Target
---@param stage string
---@return string file
local function build(builder, options, target, stage)
	const identity = getIdentity(builder, options)
	const modules = libraries.select(options.libraries or {}, target)
	const source = libraries.getPrologue(modules, builder.names.androidLibraryDirGlobal) .. options.source
	const libmain = native.compile(builder, target, support.nativeCode(options.link), source, stage)
	const linked = packaging.linkResources(builder.android, options, identity, target, stage)
	const entries = collectEntries(options, target, modules, libmain, stage)

	const file = path.join(stage, "app." .. assert(target.kind))
	if target.kind == "aab" then
		packaging.buildBundle(builder, linked, entries, stage, file)
	else
		packaging.buildApk(builder.android, linked, entries, stage, file)
	end
	return file
end

---@param builder sea.Builder
---@param options sea.AndroidAppOptions
---@return string output
function android.compile(builder, options)
	const target = builder:findTarget(options.target, "apk")
	if not target then error("android: an app needs a `target`", 0) end ---@cast target -nil
	const stage = support.temporaryPath("sea-android")
	fs.mkdirAll(stage)
	const isBuilt, result = pcall(function()
		return support.deliver(build(builder, options, target, stage),
			options.output or support.temporaryPath("sea-app", "." .. assert(target.kind)))
	end)
	fs.rmdir(stage)
	if not isBuilt then error(result, 0) end
	return result
end

return android
