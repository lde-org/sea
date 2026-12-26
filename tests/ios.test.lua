const test = require("lde-test")
const env = require("env")
const path = require("path")
const plist = require("sea.ios.plist")
const sea = require("sea")

const builder = sea.new({ cacheDir = path.join(env.tmpdir(), "sea-tests-cache") })

test.it("ios plist: encodes dictionaries, arrays, scalars and escapes XML", function()
	local xml = plist.encode({
		Alpha = "a & b < c > d \" e ' f",
		["Weird<Key>"] = true,
		Count = 3,
		Ratio = 0.5,
		List = { "x", "y", 2 },
		Empty = {},
	})
	test.includes(xml, "<string>a &amp; b &lt; c &gt; d &quot; e &apos; f</string>", xml)
	test.includes(xml, "<key>Weird&lt;Key&gt;</key>", xml)
	test.includes(xml, "<true/>", xml)
	test.includes(xml, "<integer>3</integer>", xml)
	test.includes(xml, "<real>0.5</real>", xml)
	test.includes(xml, "<array>", xml)
	test.includes(xml, "<string>x</string>", xml)
	test.includes(xml, "<integer>2</integer>", xml)
	test.includes(xml, "<key>Empty</key>\n\t<dict/>", xml)
	test.includes(xml, "<plist version=\"1.0\">", xml)
	test.includes(xml, "</plist>", xml)
end)

test.it("ios plist: mergePlist deep-merges dictionaries and replaces arrays/scalars", function()
	local base = {
		Keep = "yes",
		Nested = { A = 1, B = { C = 2 } },
		List = { 1, 2 },
		Flag = false,
	}
	local extra = {
		Flag = true,
		Nested = { B = { D = 3 }, E = 4 },
		List = { 9 },
		New = "added",
	}
	local merged = plist.merge(base, extra)
	test.deepEqual(merged, {
		Keep = "yes",
		Flag = true,
		Nested = { A = 1, B = { C = 2, D = 3 }, E = 4 },
		List = { 9 },
		New = "added",
	})
	-- inputs untouched
	test.equal(base.Flag, false)
	test.equal(base.Nested.B.D, nil)
	test.equal(#base.List, 2)
end)

test.it("ios plist: device Info.plist reflects the contract", function()
	local info = plist.build({
		executable = "myapp",
		bundleId = "dev.example.myapp",
		displayName = "My App",
		version = "1.2.3",
		build = "7",
		sdk = "iphoneos",
		extra = {
			UIFileSharingEnabled = true,
			LSSupportsOpeningDocumentsInPlace = true,
			UIApplicationSceneManifest = { UIApplicationSupportsMultipleScenes = true },
		},
	})
	test.equal(info.CFBundleIdentifier, "dev.example.myapp")
	test.equal(info.CFBundleDisplayName, "My App")
	test.equal(info.CFBundleName, "My App")
	test.equal(info.CFBundleExecutable, "myapp")
	test.equal(info.CFBundlePackageType, "APPL")
	test.equal(info.CFBundleShortVersionString, "1.2.3")
	test.equal(info.CFBundleVersion, "7")
	test.equal(info.MinimumOSVersion, "15.0")
	test.deepEqual(info.CFBundleSupportedPlatforms, { "iPhoneOS" })
	test.deepEqual(info.UIDeviceFamily, { 1, 2 })
	test.equal(info.LSRequiresIPhoneOS, true)
	test.deepEqual(info.UIRequiredDeviceCapabilities, { "arm64" })
	-- merged-last extras: booleans added, nested dictionaries merged
	test.equal(info.UIFileSharingEnabled, true)
	test.equal(info.LSSupportsOpeningDocumentsInPlace, true)
	test.deepEqual(info.UIApplicationSceneManifest, {
		UIApplicationSupportsMultipleScenes = true,
		UISceneConfigurations = {
			UIWindowSceneSessionRoleApplication = {
				{ UISceneConfigurationName = "Default Configuration", UISceneDelegateClassName = "LdeSceneDelegate" },
			},
		},
	})
	local xml = plist.encode(info)
	test.includes(xml, "<key>UILaunchScreen</key>\n\t<dict/>", xml)
end)

test.it("ios plist: simulator Info.plist has no arm64 device requirement", function()
	local info = plist.build({
		executable = "myapp",
		bundleId = "dev.example.myapp",
		displayName = "My App",
		sdk = "iphonesimulator",
	})
	test.deepEqual(info.CFBundleSupportedPlatforms, { "iPhoneSimulator" })
	test.equal(info.UIRequiredDeviceCapabilities, nil)
	test.equal(info.CFBundleShortVersionString, "0.1.0")
	test.equal(info.CFBundleVersion, "1")
end)

test.it("ios plist: an icon adds the AppIcon keys", function()
	local info = plist.build({
		executable = "myapp",
		bundleId = "dev.example.myapp",
		displayName = "My App",
		sdk = "iphonesimulator",
		hasIcon = true,
	})
	test.deepEqual(info.CFBundleIconFiles, { "AppIcon" })
	test.deepEqual(info.CFBundleIcons, { CFBundlePrimaryIcon = { CFBundleIconFiles = { "AppIcon" } } })
end)

test.it("ios: iOS targets carry the contract's platforms, triples, SDKs and app kinds", function()
	local expected = {
		["ios-aarch64"] = { platform = "ios", arch = "aarch64", triple = "arm64-apple-ios15.0", sdk = "iphoneos", kind = nil },
		["ios-aarch64-app"] = { platform = "ios", arch = "aarch64", triple = "arm64-apple-ios15.0", sdk = "iphoneos", kind = "app" },
		["ios-sim-aarch64"] = { platform = "ios-simulator", arch = "aarch64", triple = "arm64-apple-ios15.0-simulator", sdk = "iphonesimulator", kind = nil },
		["ios-sim-aarch64-app"] = { platform = "ios-simulator", arch = "aarch64", triple = "arm64-apple-ios15.0-simulator", sdk = "iphonesimulator", kind = "app" },
		["ios-sim-x86-64"] = { platform = "ios-simulator", arch = "x86-64", triple = "x86_64-apple-ios15.0-simulator", sdk = "iphonesimulator", kind = nil },
		["ios-sim-x86-64-app"] = { platform = "ios-simulator", arch = "x86-64", triple = "x86_64-apple-ios15.0-simulator", sdk = "iphonesimulator", kind = "app" },
	}
	for name, want in pairs(expected) do
		local target = assert(sea.getTarget(name))
		test.equal(target.platform, want.platform, name .. " platform")
		test.equal(target.arch, want.arch, name .. " arch")
		test.equal(target.triple, want.triple, name .. " triple")
		test.equal(sea.getIosSdk(target), want.sdk, name .. " sdk")
		test.equal(target.kind, want.kind, name .. " kind")
		test.truthy(target.ios, name .. " must be flagged ios")
		test.equal(builder:isHostTarget(target), false, name .. " is never a host build")
	end
end)

test.skipIf(jit.os == "OSX")("ios: an app is refused on other systems before anything is downloaded", function()
	const _, targetErr = builder:checkTarget(assert(sea.getTarget("ios-aarch64-app")))
	test.includes(tostring(targetErr), "require macOS")
	const app, err = builder:compileIos({ name = "app", source = "", target = "ios-aarch64-app", bundleId = "dev.example.app" })
	test.equal(app, nil)
	test.includes(tostring(err), "'ios-aarch64-app': iOS builds require macOS")
end)
