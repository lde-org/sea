--- iOS apps: an .app directory with the program, its Info.plist, its icon and a signature.
const fs = require("fs")
const path = require("path")

const launcher = require("sea.program.launcher")
const luajit = require("sea.luajit")
const plist = require("sea.ios.plist")
const signing = require("sea.ios.signing")
const support = require("sea.support")
const targets = require("sea.targets")
const xcode = require("sea.ios.xcode")

const ios = {}

---@class sea.IosAppOptions
---@field name string # the main module, and the name of the program
---@field source string? # Lua source or bytecode of the main module
---@field modules sea.Module[]? # instead of `source`: all modules, with the main one among them
---@field target string # name of an `-app` target
---@field bundleId string # e.g. "dev.example.app"
---@field displayName string? # default: the name
---@field version string?
---@field build string?
---@field icon string? # a PNG
---@field plist sea.Plist? # merged over the generated Info.plist
---@field link sea.Link? # native code; iOS cannot load any at run time
---@field compiler string? # default: Xcode's clang
---@field output string? # default: a new directory in the temporary directory

--- The package's leaf name without characters that do not belong in a file name.
---@param name string
---@return string
local function getExecutableName(name)
	const safe = (name:match("[^/]+$") or name):gsub("[^%w_%-]", "_")
	return safe ~= "" and safe or "app"
end

--- The launcher is plain C with the Lua program embedded; the glue is Objective-C and owns main/UIApplicationMain.
---@param builder sea.Builder
---@param options sea.IosAppOptions
---@param target sea.Target
---@param staging string
---@param output string
local function compileExecutable(builder, options, target, staging, output)
	const compiler = builder:findCompiler(target, options.compiler)
	const luajitPath = builder:findLuajit(target)
	const registry, libluajit = luajit.getLibraries(luajitPath)
	const code = support.nativeCode(options.link)
	const launcherPath, gluePath = path.join(staging, "launcher.c"), path.join(staging, "glue.m")
	fs.write(launcherPath, launcher.emit({
		name = options.name,
		source = options.source,
		modules = options.modules,
		libraries = {},
		link = code,
		platform = target.platform,
		names = builder.names,
	}, true))
	fs.write(gluePath, support.fill(require("sea.ios.glue"),
		{ LABEL = builder.names.label, LOG_SUBSYSTEM = builder.names.logSubsystem }))

	const args = {
		"-target", target.triple,
		"-isysroot", xcode.getSysroot(target),
		"-O2",
		"-I" .. path.join(luajitPath, "include"),
		"-I" .. staging,
		launcherPath,
		gluePath,
	}
	support.append(args, code.objects)
	support.append(args, { registry, libluajit })
	support.append(args, code.libs)
	-- Export the executable's global symbols (lde_sym, lde_preload and the lde_ios_* glue functions) so libraries
	-- can find them with dlsym.
	support.append(args, { "-Wl,-export_dynamic", "-framework", "Foundation", "-framework", "UIKit", "-lobjc", "-o", output })
	support.run(compiler, args, nil, "iOS app compilation failed")
end

---@param builder sea.Builder
---@param options sea.IosAppOptions
---@param target sea.Target
---@param staging string
---@return string appDir
local function build(builder, options, target, staging)
	const executable = getExecutableName(options.name)
	const appDir = path.join(staging, executable .. ".app")
	fs.mkdirAll(appDir)
	compileExecutable(builder, options, target, staging, path.join(appDir, executable))

	if options.icon then
		if not fs.exists(options.icon) then error("ios: icon not found: " .. options.icon, 0) end
		fs.copy(options.icon, path.join(appDir, "AppIcon.png"))
	end
	const sdk = targets.getIosSdk(target)
	fs.write(path.join(appDir, "Info.plist"), plist.encode(plist.build({
		executable = executable,
		name = executable,
		bundleId = options.bundleId,
		displayName = options.displayName or options.name,
		version = options.version,
		build = options.build,
		sdk = sdk,
		hasIcon = options.icon ~= nil,
		extra = options.plist,
	})))
	signing.sign(builder, sdk, appDir, staging)
	return appDir
end

---@param builder sea.Builder
---@param options sea.IosAppOptions
---@return string output
function ios.compile(builder, options)
	const target = builder:findTarget(options.target, "app")
	if not target then error("ios: an app needs a `target`", 0) end ---@cast target -nil
	if not options.bundleId or options.bundleId == "" then
		error("ios: an app needs a bundle identifier: set `bundleId`, e.g. \"dev.example.app\"", 0)
	end

	const staging = support.temporaryPath("sea-ios")
	fs.mkdirAll(staging)
	const isBuilt, result = pcall(function()
		return support.deliver(build(builder, options, target, staging),
			options.output or support.temporaryPath("sea-app", ".app"))
	end)
	fs.rmdir(staging)
	if not isBuilt then error(result, 0) end
	return result
end

return ios
