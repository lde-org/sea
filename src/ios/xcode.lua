--- Asks Xcode for the compiler and the SDKs of iOS.
const support = require("sea.support")
const targets = require("sea.targets")

const xcode = {}

--- Raises where iOS programs cannot be built.
---@param target sea.Target
function xcode.check(target)
	if jit.os == "OSX" then return end
	error("Cannot compile for '" .. target.name .. "': iOS builds require macOS with Xcode (xcrun), but the host is "
		.. jit.os .. ". Compile iOS targets on a macOS runner.", 0)
end

---@param target sea.Target
---@param args string[]
---@return string
local function xcrun(target, args)
	xcode.check(target)
	const command = { "--sdk", targets.getIosSdk(target) }
	support.append(command, args)
	const value = support.run("xcrun", command):match("^%s*(.-)%s*$")
	if not value or value == "" then
		error("xcrun " .. table.concat(command, " ") .. " printed nothing; is Xcode installed?", 0)
	end
	return value
end

--- The SDK's clang binary.
---@param target sea.Target
---@return string
function xcode.getClang(target)
	return xcrun(target, { "--find", "clang" })
end

--- The SDK's directory: passed as -isysroot so a bare clang finds UIKit, Foundation and the Darwin libc.
---@param target sea.Target
---@return string
function xcode.getSysroot(target)
	return xcrun(target, { "--show-sdk-path" })
end

---@param target sea.Target
---@return string
function xcode.getMissingSdkAdvice(target)
	return "the iOS SDK was not found; install Xcode and its iOS platform (xcodebuild -downloadPlatform iOS), and check "
		.. "`xcrun --sdk " .. targets.getIosSdk(target) .. " --show-sdk-path`."
end

return xcode
