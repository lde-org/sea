--- Packs an Android app with aapt2: as an APK, or with bundletool as the App Bundle a store takes.
const fs = require("fs")
const path = require("path")
const process = require("process")

const manifest = require("sea.android.manifest")
const signing = require("sea.android.signing")
const support = require("sea.support")
const tools = require("sea.android.tools")

const packaging = {}

--- The app's resources: the theme the manifest names, always, and the launcher icon when one is given -- the one
--- mipmap the launcher scales down from.
---@param options sea.AndroidAppOptions
---@param stage string
---@return string dir
local function writeResources(options, stage)
	const res = path.join(stage, "res")
	fs.mkdirAll(path.join(res, "values"))
	fs.mkdirAll(path.join(res, "values-v28"))
	const isFullscreen = options.fullscreen == true
	fs.write(path.join(res, "values", "styles.xml"), manifest.getStyles(isFullscreen, false))
	fs.write(path.join(res, "values-v28", "styles.xml"), manifest.getStyles(isFullscreen, true))
	if options.icon then
		if not fs.exists(options.icon) then error("android: icon not found: " .. options.icon, 0) end
		const mipmap = path.join(res, "mipmap-xxxhdpi")
		fs.mkdirAll(mipmap)
		fs.copy(options.icon, path.join(mipmap, "ic_launcher.png"))
	end
	return res
end

--- Compiles the manifest and the resources.
---@param android sea.AndroidOptions
---@param options sea.AndroidAppOptions
---@param identity sea.android.Identity
---@param target sea.Target
---@param stage string
---@return string linked # an APK without code, or for an App Bundle a directory
function packaging.linkResources(android, options, identity, target, stage)
	const aapt2 = tools.find(android, "aapt2", { "version" })
	const jar = tools.findJar(android)
	fs.write(path.join(stage, "AndroidManifest.xml"), manifest.build(options, identity))
	const compiled = path.join(stage, "res.zip")
	support.run(aapt2, { "compile", "--dir", writeResources(options, stage), "-o", compiled }, { cwd = stage })

	const isBundle = target.kind == "aab"
	const linked = path.join(stage, isBundle and "linked" or "unsigned.apk")
	const args = {
		"link",
		"-o", linked,
		"-I", jar,
		"--manifest", path.join(stage, "AndroidManifest.xml"),
		"--min-sdk-version", tostring(target.apiLevel or 24),
		"--target-sdk-version", tostring(manifest.TARGET_SDK),
		"--version-code", tostring(identity.versionCode),
		"--version-name", identity.versionName,
	}
	if isBundle then
		-- What bundletool reads: protocol buffers, in a directory rather than in an APK.
		fs.mkdirAll(linked)
		support.append(args, { "--proto-format", "--output-to-dir" })
	end
	-- aapt2 links `-R` units with overlay rules, under which a style has to exist already; this app's are new, so
	-- the overlay is allowed to add them.
	support.append(args, { "--auto-add-overlay", "-R", compiled })
	support.run(aapt2, args, { cwd = stage })
	return linked
end

---@param android sea.AndroidOptions
---@return string
local function findZip(android)
	return tools.find(android, "zip", { "-h" })
end

---@param android sea.AndroidOptions
---@param unsigned string # the APK from `linkResources`
---@param entries string[] # what else belongs into it, in `stage`: `lib`, and `classes.dex`
---@param stage string
---@param output string
function packaging.buildApk(android, unsigned, entries, stage, output)
	const args = { "-q", "-r", unsigned }
	support.append(args, entries)
	support.run(findZip(android), args, { cwd = stage })

	-- Alignment only saves memory, so an app is fine without zipalign.
	local aligned = unsigned
	const zipalign = android.zipalign or process.exec("zipalign", { "-h" }) == 0 and "zipalign" or nil
	if zipalign then
		aligned = path.join(stage, "aligned.apk")
		support.run(zipalign, { "-f", "4", unsigned, aligned }, { cwd = stage })
	end
	signing.signApk(android, aligned, output)
end

--- Lays an app linked as protocol buffers out as the one module of an App Bundle.
---@param linked string
---@param entries string[]
---@param stage string
---@return string dir
local function layOutModule(linked, entries, stage)
	const module = path.join(stage, "base")
	fs.mkdirAll(path.join(module, "manifest"))
	fs.move(path.join(linked, "AndroidManifest.xml"), path.join(module, "manifest", "AndroidManifest.xml"))
	fs.move(path.join(linked, "resources.pb"), path.join(module, "resources.pb"))
	if fs.isdir(path.join(linked, "res")) then fs.move(path.join(linked, "res"), path.join(module, "res")) end
	for _, entry in ipairs(entries) do
		if entry == "classes.dex" then
			fs.mkdirAll(path.join(module, "dex"))
			fs.move(path.join(stage, entry), path.join(module, "dex", entry))
		else
			fs.move(path.join(stage, entry), path.join(module, entry))
		end
	end
	return module
end

---@param android sea.AndroidOptions
---@return string program
---@return string[] args # that come first
local function findBundletool(android)
	const chosen = android.bundletool
	if not chosen then
		if process.exec("bundletool", { "version" }) == 0 then return "bundletool", {} end
		error("android: an App Bundle is built by bundletool: put it on PATH, or set the option `android.bundletool` to the "
			.. "jar from https://github.com/google/bundletool/releases", 0)
	end ---@cast chosen -nil
	if chosen:sub(-4) == ".jar" then return "java", { "-jar", chosen } end
	return chosen, {}
end

--- Builds the App Bundle: what a store takes, and makes each device's APK from.
---@param builder sea.Builder
---@param linked string # the directory from `linkResources`
---@param entries string[] # what else belongs into it, in `stage`: `lib`, and `classes.dex`
---@param stage string
---@param output string
function packaging.buildBundle(builder, linked, entries, stage, output)
	const base = path.join(stage, "base.zip")
	support.run(findZip(builder.android), { "-q", "-r", base, "." }, { cwd = layOutModule(linked, entries, stage) })
	-- Libraries are unpacked when the app is installed, as an APK's are here: one that could not be linked in is
	-- opened by its path.
	const config = path.join(stage, "BundleConfig.json")
	fs.write(config, '{ "optimizations": { "uncompressNativeLibraries": { "enabled": false } } }')

	const program, args = findBundletool(builder.android)
	support.append(args, { "build-bundle", "--modules=" .. base, "--config=" .. config, "--output=" .. output })
	support.run(program, args, { cwd = stage })
	signing.signBundle(builder, output)
end

return packaging
