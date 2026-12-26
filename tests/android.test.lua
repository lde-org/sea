const test = require("lde-test")
const launcher = require("sea.android.native")
const libraries = require("sea.android.libraries")
const manifest = require("sea.android.manifest")
const sea = require("sea")

const IDENTITY = { packageName = "dev.example.app", versionCode = 7, versionName = "1.2" }

test.it("android: the manifest has what the options name, escaped", function()
	const xml = manifest.build({
		name = "app", source = "", target = "android-aarch64-apk", packageName = "unused",
		label = 'Salt & "Pepper"',
		permissions = { "android.permission.INTERNET" },
		dex = "classes.dex",
		services = { { name = "dev.example.Player", foregroundServiceType = "mediaPlayback" } },
		providers = { { name = "dev.example.Files", authority = "files", exported = true, actions = { "dev.example.OPEN" } } },
	}, IDENTITY)
	test.includes(xml, 'package="dev.example.app" android:versionCode="7" android:versionName="1.2"')
	test.includes(xml, 'android:label="Salt &amp; &quot;Pepper&quot;"')
	test.includes(xml, '<uses-permission android:name="android.permission.INTERNET" />')
	test.includes(xml, 'android:hasCode="true"')
	test.includes(xml, 'android:foregroundServiceType="mediaPlayback"')
	test.includes(xml, 'android:authorities="dev.example.app.files" android:exported="true"')
	test.includes(xml, '<action android:name="dev.example.OPEN" />')
end)

test.it("android: libraries which are shipped as files are found by both ways to load them", function()
	const prologue = libraries.getPrologue({ { name = "image.stb", path = "stb.so" } }, "SEA_TEST_LIBRARY_DIR")
	const chunk = assert(loadstring(prologue))
	const ffi = require("ffi")
	const load = ffi.load
	---@type string?
	local loaded
	ffi.load = function(name)
		loaded = name
		return ffi.C
	end
	rawset(_G, "SEA_TEST_LIBRARY_DIR", "/data/lib")
	const isRun, err = pcall(function()
		chunk()
		ffi.load("stb")
	end)
	rawset(_G, "SEA_TEST_LIBRARY_DIR", nil)
	ffi.load = load
	test.truthy(isRun, tostring(err))
	test.equal(loaded, "/data/lib/libmodule_image_stb.so")
	test.equal(type(package.preload["image.stb"]), "function")
	rawset(package.preload, "image.stb", nil)
end)

test.it("android: the launcher has the names which the caller chose", function()
	const builder = sea.new({ cacheDir = "unused", names = { androidAppGlobal = "MY_APP", label = "mine" } })
	const code = launcher.emitLauncher(builder.names, {
		{ name = "a.b", module = "luaopen_a_b", symbols = { { name = "luaopen_a_b", kind = "func" } } },
	})
	test.includes(code, 'lua_setglobal(L, "MY_APP");')
	test.includes(code, 'lua_setglobal(L, "ANDROID_LIBRARY_DIR");')
	test.includes(code, '__android_log_write(ANDROID_LOG_ERROR, "mine"')
	test.includes(code, 'lua_setfield(L, -2, "a.b");')
	test.falsy(code:find("@[A-Z_]+@"), "every part of the template has a value")
end)

test.it("android: an app needs an id", function()
	---@type table<string, string>
	const options = { name = "app", source = "", target = "android-aarch64-apk" }
	const file, err = sea.new({ cacheDir = "unused" }):compileAndroid(options --[[@as sea.AndroidAppOptions]])
	test.equal(file, nil)
	test.includes(tostring(err), "packageName")
end)
