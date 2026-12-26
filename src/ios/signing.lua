--- Signs iOS apps.
const fs = require("fs")
const path = require("path")

const support = require("sea.support")

const signing = {}

--- Puts the provisioning profile into the app, and takes its entitlements out of it.
---@param profile string
---@param appDir string
---@param staging string
---@return string file # the entitlements
local function embedProfile(profile, appDir, staging)
	if not fs.exists(profile) then error("the provisioning profile does not exist: " .. profile, 0) end
	fs.copy(profile, path.join(appDir, "embedded.mobileprovision"))
	const decoded = path.join(staging, "profile.plist")
	-- `security cms -D` writes the decoded plist to stdout.
	fs.write(decoded, support.run("security", { "cms", "-D", "-i", profile }, nil,
		"Could not decode the provisioning profile " .. profile))
	const entitlements = path.join(staging, "entitlements.plist")
	support.run("plutil", { "-extract", "Entitlements", "xml1", "-o", entitlements, decoded })
	return entitlements
end

---@param builder sea.Builder
---@param sdk string
---@param appDir string
---@param staging string
function signing.sign(builder, sdk, appDir, staging)
	if sdk == "iphonesimulator" then
		-- The simulator only checks that the signature is present and valid.
		support.run("codesign", { "--force", "--sign", "-", "--timestamp=none", appDir })
		return
	end
	const identity, profile = builder.ios.signIdentity, builder.ios.provisioningProfile
	if not identity then
		builder:warn(path.basename(appDir)
			.. " is unsigned: set the options `ios.signIdentity` and `ios.provisioningProfile` to sign it for a device")
		return
	end ---@cast identity -nil
	const args = { "--force", "--sign", identity }
	if profile then support.append(args, { "--entitlements", embedProfile(profile, appDir, staging) }) end
	args[#args + 1] = appDir
	support.run("codesign", args)
end

return signing
