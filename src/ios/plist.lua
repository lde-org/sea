--- The Info.plist of an iOS app: what is in it, and how it is written as XML.

---@alias sea.Plist.Value string | number | boolean | sea.Plist
--- A dictionary, or an array.
---@alias sea.Plist table<string | integer, sea.Plist.Value>

const plist = {}

---@param value string
local function xmlEscape(value)
	return (value:gsub("[&<>\"']", {
		["&"] = "&amp;",
		["<"] = "&lt;",
		[">"] = "&gt;",
		['"'] = "&quot;",
		["'"] = "&apos;",
	}))
end

--- A Lua table is an array when it has at least one element and every key is
--- the sequence 1..n. An empty table encodes as an empty <dict/>: JSON cannot
--- tell an empty array from an empty object, and the one empty container the
--- Info.plist needs (UILaunchScreen) is a dictionary.
---@param value sea.Plist
local function isArray(value)
	local count = 0
	for _ in pairs(value) do count = count + 1 end
	if count == 0 then return false end
	local n = #value
	if n ~= count then return false end
	for i = 1, n do
		if value[i] == nil then return false end
	end
	return true
end

---@param value sea.Plist.Value
---@param indent string
---@param out string[]
local function encodeValue(value, indent, out)
	const valueType = type(value)
	if valueType == "boolean" then
		out[#out + 1] = indent .. (value and "<true/>" or "<false/>")
	elseif valueType == "number" then
		if value ~= value or value == math.huge or value == -math.huge then
			error("cannot encode a non-finite number in a property list", 0)
		end
		if value == math.floor(value) then
			out[#out + 1] = indent .. "<integer>" .. string.format("%d", value) .. "</integer>"
		else
			out[#out + 1] = indent .. "<real>" .. string.format("%.17g", value) .. "</real>"
		end
	elseif valueType == "string" then
		out[#out + 1] = indent .. "<string>" .. xmlEscape(value) .. "</string>"
	elseif valueType == "table" then
		if isArray(value) then
			out[#out + 1] = indent .. "<array>"
			for _, element in ipairs(value) do
				encodeValue(element, indent .. "\t", out)
			end
			out[#out + 1] = indent .. "</array>"
		else
			local keys = {}
			for key in pairs(value) do
				if type(key) ~= "string" then
					error("property list dictionary keys must be strings, got " .. type(key), 0)
				end
				keys[#keys + 1] = key
			end
			if #keys == 0 then
				out[#out + 1] = indent .. "<dict/>"
			else
				table.sort(keys)
				out[#out + 1] = indent .. "<dict>"
				for _, key in ipairs(keys) do
					out[#out + 1] = indent .. "\t<key>" .. xmlEscape(key) .. "</key>"
					encodeValue(value[key] --[[@as sea.Plist.Value]], indent .. "\t", out)
				end
				out[#out + 1] = indent .. "</dict>"
			end
		end
	else
		error("cannot encode a " .. valueType .. " in a property list", 0)
	end
end

--- Encode a Lua value as an XML property list document. Dictionaries emit keys
--- in sorted order so the same app always produces the same Info.plist.
---@param value sea.Plist
---@return string
function plist.encode(value)
	if type(value) ~= "table" then
		error("a property list document must be a dictionary", 0)
	end
	const out = {
		'<?xml version="1.0" encoding="UTF-8"?>',
		'<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">',
		'<plist version="1.0">',
	}
	encodeValue(value, "", out)
	out[#out + 1] = "</plist>"
	return table.concat(out, "\n") .. "\n"
end

--- Deep-merge `extra` over `base`: dictionaries merge recursively, arrays and
--- scalars replace whole. Returns a new table; inputs are not mutated.
---@param base sea.Plist
---@param extra sea.Plist
---@return sea.Plist
function plist.merge(base, extra)
	const result = {}
	for key, value in pairs(base) do result[key] = value end
	for key, value in pairs(extra) do
		const current = result[key]
		if type(value) == "table" and type(current) == "table"
			and not isArray(value) and not isArray(current) then
			result[key] = plist.merge(current, value)
		else
			result[key] = value
		end
	end
	return result
end

--- The generated Info.plist dictionary. `opts.sdk` is "iphoneos" or
--- "iphonesimulator"; `opts.extra` is merged
--- last so an app can add keys or override any generated one.
---@param opts { executable: string, bundleId: string, name?: string, displayName?: string, version?: string, build?: string, sdk?: string, hasIcon?: boolean, extra?: sea.Plist }
---@return sea.Plist
function plist.build(opts)
	const sdk = opts.sdk or "iphoneos"
	const isDevice = sdk == "iphoneos"
	const displayName = opts.displayName or opts.name or opts.executable
	const info = {
		CFBundleDevelopmentRegion = "en",
		CFBundleExecutable = opts.executable,
		CFBundleIdentifier = opts.bundleId,
		CFBundleInfoDictionaryVersion = "6.0",
		CFBundleName = opts.name or displayName,
		CFBundleDisplayName = displayName,
		CFBundlePackageType = "APPL",
		CFBundleShortVersionString = opts.version or "0.1.0",
		CFBundleVersion = opts.build or "1",
		MinimumOSVersion = "15.0",
		CFBundleSupportedPlatforms = { isDevice and "iPhoneOS" or "iPhoneSimulator" },
		UIDeviceFamily = { 1, 2 },
		LSRequiresIPhoneOS = true,
		UILaunchScreen = {},
		UIApplicationSceneManifest = {
			UIApplicationSupportsMultipleScenes = false,
			UISceneConfigurations = {
				UIWindowSceneSessionRoleApplication = {
					{
						UISceneConfigurationName = "Default Configuration",
						UISceneDelegateClassName = "LdeSceneDelegate",
					},
				},
			},
		},
	}
	if isDevice then
		info.UIRequiredDeviceCapabilities = { "arm64" }
	end
	if opts.hasIcon then
		info.CFBundleIconFiles = { "AppIcon" }
		info.CFBundleIcons = {
			CFBundlePrimaryIcon = {
				CFBundleIconFiles = { "AppIcon" },
			},
		}
	end
	return plist.merge(info, opts.extra or {})
end

return plist
