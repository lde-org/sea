--- What sea can build for.

const targets = {}

---@class sea.Target
---@field name string # e.g. "linux-x86-64"
---@field platform string # "linux" | "windows" | "macos" | "freebsd" | "ios" | "ios-simulator" | "web", also in the name of the LuaJIT build
---@field arch string # "x86-64" | "aarch64" | "wasm32"
---@field libc? string # "gnu" | "musl" | "android"; nil where the LuaJIT build has no libc in its name
---@field triple string # what clang calls it
---@field kind? "apk" | "aab" | "app" | "web" # what is made, if it is not an executable
---@field android? boolean # Android target (bionic)
---@field apiLevel? number # Android API level
---@field abi? string # Android ABI directory, e.g. arm64-v8a
---@field ios? boolean # iOS target (device or simulator)
---@field sdk? "iphoneos" | "iphonesimulator" # Xcode SDK an iOS target compiles against

---@type table<string, sea.Target>
targets.all = {
	["linux-x86-64"]    = { name = "linux-x86-64",    platform = "linux",   arch = "x86-64",  libc = "gnu",     triple = "x86_64-linux-gnu" },
	["linux-aarch64"]   = { name = "linux-aarch64",   platform = "linux",   arch = "aarch64", libc = "gnu",     triple = "aarch64-linux-gnu" },
	["windows-x86-64"]  = { name = "windows-x86-64",  platform = "windows", arch = "x86-64",  libc = "gnu",     triple = "x86_64-w64-windows-gnu" },
	["windows-aarch64"] = { name = "windows-aarch64", platform = "windows", arch = "aarch64", libc = "gnu",     triple = "aarch64-w64-windows-gnu" },
	["macos-x86-64"]    = { name = "macos-x86-64",    platform = "macos",   arch = "x86-64",                  triple = "x86_64-apple-darwin" },
	["macos-aarch64"]   = { name = "macos-aarch64",   platform = "macos",   arch = "aarch64",                 triple = "aarch64-apple-darwin" },
	["freebsd-x86-64"]  = { name = "freebsd-x86-64",  platform = "freebsd", arch = "x86-64",                  triple = "x86_64-unknown-freebsd" },
	["freebsd-aarch64"] = { name = "freebsd-aarch64", platform = "freebsd", arch = "aarch64",                 triple = "aarch64-unknown-freebsd" },
	["android-aarch64"] = { name = "android-aarch64", platform = "linux",   arch = "aarch64", libc = "android", triple = "aarch64-linux-android24", android = true, apiLevel = 24, abi = "arm64-v8a" },
	["android-aarch64-apk"] = { name = "android-aarch64-apk", platform = "linux", arch = "aarch64", libc = "android", triple = "aarch64-linux-android24", kind = "apk", android = true, apiLevel = 24, abi = "arm64-v8a" },
	["android-aarch64-aab"] = { name = "android-aarch64-aab", platform = "linux", arch = "aarch64", libc = "android", triple = "aarch64-linux-android24", kind = "aab", android = true, apiLevel = 24, abi = "arm64-v8a" },
	["android-x86-64"] = { name = "android-x86-64", platform = "linux",   arch = "x86-64",  libc = "android", triple = "x86_64-linux-android24", android = true, apiLevel = 24, abi = "x86_64" },
	["android-x86-64-apk"] = { name = "android-x86-64-apk", platform = "linux", arch = "x86-64", libc = "android", triple = "x86_64-linux-android24", kind = "apk", android = true, apiLevel = 24, abi = "x86_64" },
	["android-x86-64-aab"] = { name = "android-x86-64-aab", platform = "linux", arch = "x86-64", libc = "android", triple = "x86_64-linux-android24", kind = "aab", android = true, apiLevel = 24, abi = "x86_64" },
	-- iOS. The platform doubles as the LuaJIT dist platform name, so a simulator
	-- target resolves libluajit-ios-simulator-<arch> and a device target
	-- libluajit-ios-<arch> (the release layout: libluajit-<platform>-<arch>).
	["ios-aarch64"] = { name = "ios-aarch64", platform = "ios", arch = "aarch64", triple = "arm64-apple-ios15.0", ios = true, sdk = "iphoneos" },
	["ios-aarch64-app"] = { name = "ios-aarch64-app", platform = "ios", arch = "aarch64", triple = "arm64-apple-ios15.0", kind = "app", ios = true, sdk = "iphoneos" },
	["ios-sim-aarch64"] = { name = "ios-sim-aarch64", platform = "ios-simulator", arch = "aarch64", triple = "arm64-apple-ios15.0-simulator", ios = true, sdk = "iphonesimulator" },
	["ios-sim-aarch64-app"] = { name = "ios-sim-aarch64-app", platform = "ios-simulator", arch = "aarch64", triple = "arm64-apple-ios15.0-simulator", kind = "app", ios = true, sdk = "iphonesimulator" },
	["ios-sim-x86-64"] = { name = "ios-sim-x86-64", platform = "ios-simulator", arch = "x86-64", triple = "x86_64-apple-ios15.0-simulator", ios = true, sdk = "iphonesimulator" },
	["ios-sim-x86-64-app"] = { name = "ios-sim-x86-64-app", platform = "ios-simulator", arch = "x86-64", triple = "x86_64-apple-ios15.0-simulator", kind = "app", ios = true, sdk = "iphonesimulator" },
	-- A directory of static files for a web server.
	["web"] = { name = "web", platform = "web", arch = "wasm32", triple = "wasm32-unknown-emscripten", kind = "web" },
}

--- Finds a target by its name.
---@param name string
---@return sea.Target? target
---@return string? err # lists the valid names when the target is unknown
function targets.get(name)
	const target = targets.all[name]
	if target then return target end
	---@type string[]
	const names = {}
	for known in pairs(targets.all) do names[#names + 1] = known end
	table.sort(names)
	return nil, "Unknown compile target '" .. name .. "' (expected one of: " .. table.concat(names, ", ") .. ")"
end

--- The Xcode SDK of an iOS target: "iphoneos" for a device, "iphonesimulator" for the simulator.
---@param target sea.Target
---@return string
function targets.getIosSdk(target)
	return target.sdk or (target.platform == "ios" and "iphoneos" or "iphonesimulator")
end

return targets
