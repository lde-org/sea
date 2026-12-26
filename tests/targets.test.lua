const test = require("lde-test")
const env = require("env")
const fs = require("fs")
const path = require("path")
const sea = require("sea")

const base = path.join(env.tmpdir(), "sea-targets-tests")
fs.rmdir(base)

test.it("targets: each one uses a LuaJIT build which the releases have", function()
	-- The libluajit-* tarballs that lde-org/luajit actually publishes (verified against the release assets), or
	-- lunajit/lunajit for the web.
	---@type table<string, string>
	const expectedDists = {
		["linux-x86-64"]    = "libluajit-linux-x86-64-gnu",
		["linux-aarch64"]   = "libluajit-linux-aarch64-gnu",
		["windows-x86-64"]  = "libluajit-windows-x86-64-gnu",
		["windows-aarch64"] = "libluajit-windows-aarch64-gnu",
		["macos-x86-64"]    = "libluajit-macos-x86-64",
		["macos-aarch64"]   = "libluajit-macos-aarch64",
		["freebsd-x86-64"]  = "libluajit-freebsd-x86-64",
		["freebsd-aarch64"] = "libluajit-freebsd-aarch64",
		["android-aarch64"] = "libluajit-linux-aarch64-android",
		["android-aarch64-apk"] = "libluajit-linux-aarch64-android",
		["android-x86-64"] = "libluajit-linux-x86-64-android",
		["android-x86-64-apk"] = "libluajit-linux-x86-64-android",
		["android-aarch64-aab"] = "libluajit-linux-aarch64-android",
		["android-x86-64-aab"] = "libluajit-linux-x86-64-android",
		["ios-aarch64"] = "libluajit-ios-aarch64",
		["ios-aarch64-app"] = "libluajit-ios-aarch64",
		["ios-sim-aarch64"] = "libluajit-ios-simulator-aarch64",
		["ios-sim-aarch64-app"] = "libluajit-ios-simulator-aarch64",
		["ios-sim-x86-64"] = "libluajit-ios-simulator-x86-64",
		["ios-sim-x86-64-app"] = "libluajit-ios-simulator-x86-64",
		["web"] = "libluajit-web-wasm32-2",
	}

	const builder = sea.new({ cacheDir = base })
	for name, target in pairs(sea.targets) do
		const distName = expectedDists[name]
		test.truthy(distName, "no expected LuaJIT build for target " .. name) ---@cast distName -nil
		-- A header is all that is looked for, so nothing is downloaded.
		const include = path.join(base, distName, "include")
		fs.mkdirAll(include)
		fs.write(path.join(include, "lua.h"), "")
		test.equal(builder:getLuajitPath(target), path.join(base, distName), name)
	end
end)

test.it("targets: an unknown one is an error with the valid names", function()
	const target, err = sea.getTarget("x86_64-pc-linux-gnu")
	test.equal(target, nil)
	test.includes(tostring(err), "expected one of")
	const file, compileErr = sea.new({ cacheDir = base }):compile({ name = "app", source = "", target = "nope" })
	test.equal(file, nil)
	test.includes(tostring(compileErr), "Unknown compile target 'nope'")
end)

test.it("targets: a function refuses the targets of another one", function()
	const file, err = sea.new({ cacheDir = base }):compile({ name = "app", source = "", target = "android-aarch64-apk" })
	test.equal(file, nil)
	test.includes(tostring(err), "compileAndroid")
end)
