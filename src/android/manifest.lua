--- The AndroidManifest.xml of an app, and the theme it names.

const manifest = {}

-- The Android version the app says it was made for: what a store asks of a new app. From this one on the
-- system stops sending the back key to an app that has not opted out of its predictive gesture, and a
-- NativeActivity has no other way to hear it, so the manifest opts out (`enableOnBackInvokedCallback`).
manifest.TARGET_SDK = 36

---@param value string | number
local function xmlEscape(value)
	return (tostring(value):gsub("&", "&amp;"):gsub("<", "&lt;"):gsub(">", "&gt;"):gsub('"', "&quot;"))
end

--- The theme the manifest names. By default the system bars stay visible while the window is
--- laid out under them, which is what an app that pads its own UI by the bar heights expects.
--- Android 15 enforces that layout for apps targeting 35; on older releases the translucent bars
--- make it so, and the material base keeps the action bar and title out of the way. A fullscreen
--- app (a game, a video player) hides the status bar instead and takes its space as well.
---
--- The window may draw into the display cutout from Android 9 on (`hasCutout`), so the app's own
--- padding is the only thing between its UI and a notch. Before 9 the attribute does not exist.
---@param isFullscreen boolean
---@param hasCutout boolean
---@return string
function manifest.getStyles(isFullscreen, hasCutout)
	return ([[
<resources>
	<style name="AppTheme" parent="android:Theme.Material.NoActionBar">
		<item name="android:windowTranslucentStatus">true</item>
		<item name="android:windowTranslucentNavigation">true</item>
		<item name="android:windowActionBar">false</item>
		<item name="android:windowNoTitle">true</item>
		<item name="android:windowFullscreen">%s</item>
%s	</style>
</resources>
]]):format(isFullscreen and "true" or "false",
		hasCutout and '\t\t<item name="android:windowLayoutInDisplayCutoutMode">shortEdges</item>\n' or "")
end

---@param service sea.AndroidService
local function getServiceElement(service)
	const kind = service.foregroundServiceType
	return ('\t\t<service android:name="%s" android:exported="false"%s />\n'):format(xmlEscape(service.name),
		kind and (' android:foregroundServiceType="%s"'):format(xmlEscape(kind)) or "")
end

--- An authority belongs to one installed app, so it starts with this app's id: two editions of an app under
--- different ids can then be installed side by side.
---@param provider sea.AndroidProvider
---@param packageName string
local function getProviderElement(provider, packageName)
	---@type string[]
	const actions = {}
	for _, action in ipairs(provider.actions or {}) do
		actions[#actions + 1] = ('\t\t\t\t<action android:name="%s" />\n'):format(xmlEscape(action))
	end
	return ('\t\t<provider android:name="%s" android:authorities="%s.%s" android:exported="%s" android:grantUriPermissions="%s"%s>\n%s\t\t</provider>\n')
		:format(xmlEscape(provider.name), packageName, xmlEscape(provider.authority),
			provider.exported and "true" or "false", provider.grantUriPermissions and "true" or "false",
			provider.permission and (' android:permission="%s"'):format(xmlEscape(provider.permission)) or "",
			#actions > 0 and "\t\t\t<intent-filter>\n" .. table.concat(actions) .. "\t\t\t</intent-filter>\n" or "")
end

---@param options sea.AndroidAppOptions
---@param identity sea.android.Identity
---@return string
function manifest.build(options, identity)
	---@type string[], string[]
	const permissions, components = {}, {}
	for _, name in ipairs(options.permissions or {}) do
		permissions[#permissions + 1] = ('\t<uses-permission android:name="%s" />\n'):format(xmlEscape(name))
	end
	-- Android starts services and providers from the app's classes.dex and nowhere else, which is why an app
	-- with one ships `dex` too.
	for _, service in ipairs(options.services or {}) do components[#components + 1] = getServiceElement(service) end
	for _, provider in ipairs(options.providers or {}) do
		components[#components + 1] = getProviderElement(provider, identity.packageName)
	end
	return ([[
<manifest xmlns:android="http://schemas.android.com/apk/res/android"
	package="%s" android:versionCode="%d" android:versionName="%s">
%s	<uses-feature android:name="android.hardware.vulkan.version" android:required="false" />
	<uses-feature android:name="android.hardware.touchscreen" android:required="false" />
	<application android:hasCode="%s" android:extractNativeLibs="true" android:enableOnBackInvokedCallback="false"%s
		android:label="%s" android:theme="@style/AppTheme">
		<activity android:name="android.app.NativeActivity" android:exported="true"
			android:screenOrientation="fullSensor"
			android:configChanges="orientation|screenSize|keyboardHidden|screenLayout|smallestScreenSize|uiMode">
			<meta-data android:name="android.app.lib_name" android:value="main" />
			<intent-filter>
				<action android:name="android.intent.action.MAIN" />
				<category android:name="android.intent.category.LAUNCHER" />
			</intent-filter>
		</activity>
%s	</application>
</manifest>
]]):format(identity.packageName, identity.versionCode, xmlEscape(identity.versionName), table.concat(permissions),
		options.dex and "true" or "false", options.icon and ' android:icon="@mipmap/ic_launcher"' or "",
		xmlEscape(options.label or options.name), table.concat(components))
end

return manifest
