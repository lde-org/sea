--- Finds the Android SDK, the NDK and their programs.
const env = require("env")
const fs = require("fs")
const path = require("path")
const process = require("process")

const tools = {}

---@param name string
---@return string?
local function getVariable(name)
	const value = env.var(name)
	return value ~= "" and value or nil
end

--- A program which an option names, or the one on PATH.
---@param android sea.AndroidOptions
---@param name "aapt2" | "apksigner" | "jarsigner" | "keytool" | "zip"
---@param versionArgs string[] # with which it does nothing
---@return string
function tools.find(android, name, versionArgs)
	const chosen = android[name]
	if chosen then return chosen end
	if process.exec(name, versionArgs) == 0 then return name end
	error("android: cannot find " .. name .. " on PATH. Put it there, or set the option `android." .. name .. "`", 0)
end

---@param sdk string
---@return string?
local function findNewestNdk(sdk)
	const dir = path.join(sdk, "ndk")
	if not fs.isdir(dir) then
		const bundle = path.join(sdk, "ndk-bundle")
		return fs.isdir(bundle) and bundle or nil
	end
	---@type string?
	local newest
	for entry in fs.readdir(dir) do
		if not newest or entry.name > newest then newest = entry.name end
	end
	return newest and path.join(dir, newest) or nil
end

---@param android sea.AndroidOptions
---@return string?
local function findSdk(android)
	return android.sdk or getVariable("ANDROID_HOME") or getVariable("ANDROID_SDK_ROOT")
end

---@param android sea.AndroidOptions
---@return string?
local function findNdk(android)
	const chosen = android.ndk or getVariable("ANDROID_NDK_HOME") or getVariable("ANDROID_NDK_ROOT")
	if chosen then return chosen end
	const sdk = findSdk(android)
	const found = sdk and findNewestNdk(sdk)
	if found then return found end
	const home = getVariable("HOME")
	if not home then return nil end
	-- Where Android Studio puts it.
	return findNewestNdk(path.join(home, "Library", "Android", "sdk")) or findNewestNdk(path.join(home, "Android", "Sdk"))
end

---@param android sea.AndroidOptions
---@return string dir
function tools.findGlue(android)
	if android.glue then return android.glue end
	const ndk = findNdk(android)
	if ndk then return path.join(ndk, "sources", "android", "native_app_glue") end
	error("android: cannot find the NDK. Set the option `android.ndk`, or ANDROID_NDK_HOME", 0)
end

--- The android.jar of the newest platform.
---@param android sea.AndroidOptions
---@return string
function tools.findJar(android)
	if android.jar then return android.jar end
	const sdk = findSdk(android)
	const platforms = sdk and path.join(sdk, "platforms")
	---@type string?
	local newest
	local newestLevel = 0
	if platforms and fs.isdir(platforms) then
		for entry in fs.readdir(platforms) do
			const level = tonumber(entry.name:match("^android%-(%d+)$"))
			const jar = path.join(platforms, entry.name, "android.jar")
			if level and level > newestLevel and fs.exists(jar) then newest, newestLevel = jar, level end
		end
	end
	return newest or error("android: cannot find an android.jar. Set the option `android.sdk`, or ANDROID_HOME", 0)
end

---@param ndk string
---@param name string
local function toolchainDir(ndk, name)
	const system = jit.os == "Windows" and "windows" or jit.os == "OSX" and "darwin" or "linux"
	const arch = jit.arch == "arm64" and "arm64" or "x86_64"
	return path.join(ndk, "toolchains", "llvm", "prebuilt", system .. "-" .. arch, name)
end

--- The clang of the NDK. Its wrapper for the target, e.g. aarch64-linux-android24-clang, already carries the
--- target, sysroot and compiler-rt builtins, so using it avoids asking a host clang to link with a target runtime it
--- does not ship.
---@param android sea.AndroidOptions
---@param target sea.Target
---@return string
function tools.findCompiler(android, target)
	if android.compiler then return android.compiler end
	const ndk = findNdk(android)
	const bin = ndk and toolchainDir(ndk, "bin")
	if not bin or not fs.isdir(bin) then
		error("android: cannot find the clang of the NDK, which has the libraries of the system"
			.. (ndk and " (looked in " .. ndk .. ")" or "") .. ". Set the option `android.ndk` or `android.compiler`, or ANDROID_NDK_HOME", 0)
	end ---@cast bin -nil

	const wrapper = path.join(bin, target.triple .. "-clang")
	for _, candidate in ipairs(jit.os == "Windows" and { wrapper, wrapper .. ".cmd" } or { wrapper }) do
		if fs.exists(candidate) and process.exec(candidate, { "--version" }) == 0 then return candidate end
	end

	-- Some NDK extractions turn the `clang` symlink into a text file. Fall back to the versioned binary, which
	-- needs the target and the sysroot, see `getTargetFlags`.
	---@type string?
	local newest
	local newestVersion = 0
	for entry in fs.readdir(bin) do
		const version = tonumber(entry.name:match("^clang%-(%d+)$") or entry.name:match("^clang%-(%d+)%.exe$"))
		if version and version > newestVersion then newest, newestVersion = entry.name, version end
	end
	return newest and path.join(bin, newest) or error("android: the NDK in " .. tostring(ndk) .. " has no clang", 0)
end

--- What a compiler that is not a wrapper of the NDK has to be told.
---@param android sea.AndroidOptions
---@param compiler string
---@param target sea.Target
---@return string[]
function tools.getTargetFlags(android, compiler, target)
	if not android.compiler and compiler:find(target.triple .. "-clang", 1, true) then return {} end
	const ndk = findNdk(android)
	const sysroot = ndk and toolchainDir(ndk, "sysroot")
	if not sysroot or not fs.isdir(sysroot) then return {} end
	return { "--target=" .. target.triple, "--sysroot=" .. sysroot }
end

return tools
