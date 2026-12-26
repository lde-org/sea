--- Signs Android apps.
const env = require("env")
const fs = require("fs")
const path = require("path")

const support = require("sea.support")
const tools = require("sea.android.tools")

const signing = {}

-- The passwords are given to the signing tools in variables rather than on their command lines, which every process
-- on the machine can read.
const STORE_PASSWORD, KEY_PASSWORD = "SEA_KEYSTORE_PASSWORD", "SEA_KEY_PASSWORD"

--- The key an app is signed with.
---@class sea.android.Key
---@field keystore string
---@field alias string
---@field environment table<string, string> # the passwords
---@field isDebug boolean

---@param android sea.AndroidOptions
---@return sea.android.Key
local function getKey(android)
	const home = env.var("HOME") or "."
	---@type table<string, string>
	const environment = {}
	const keyPassword = android.keyPassword or android.keystorePassword
	if android.keystorePassword then environment[STORE_PASSWORD] = android.keystorePassword end
	if keyPassword then environment[KEY_PASSWORD] = keyPassword end
	return {
		keystore = android.keystore or path.join(home, ".android", "debug.keystore"),
		alias = android.keyAlias or "androiddebugkey",
		environment = environment,
		isDebug = android.keystore == nil,
	}
end

--- Makes the debug key, as Android's own tools do.
---@param keystore string
---@param keytool string
local function ensureKeystore(keystore, keytool)
	if fs.exists(keystore) then return end
	fs.mkdirAll(path.dirname(keystore))
	support.run(keytool, {
		"-genkeypair", "-v",
		"-keystore", keystore,
		"-storepass", "android",
		"-alias", "androiddebugkey",
		"-keypass", "android",
		"-keyalg", "RSA",
		"-keysize", "2048",
		"-validity", "10000",
		"-dname", "CN=Android Debug,O=Android,C=US",
	})
end

---@param key sea.android.Key
---@param variable string
local function getPasswordSource(key, variable)
	return key.environment[variable] and "env:" .. variable or "pass:android"
end

---@param android sea.AndroidOptions
---@param aligned string # the unsigned APK
---@param output string
function signing.signApk(android, aligned, output)
	const apksigner = tools.find(android, "apksigner", { "version" })
	const key = getKey(android)
	ensureKeystore(key.keystore, tools.find(android, "keytool", { "-help" }))
	support.run(apksigner, {
		"sign",
		"--ks", key.keystore,
		"--ks-pass", getPasswordSource(key, STORE_PASSWORD),
		"--key-pass", getPasswordSource(key, KEY_PASSWORD),
		"--ks-key-alias", key.alias,
		"--out", output,
		aligned,
	}, { env = key.environment })
	support.run(apksigner, { "verify", output })
end

--- Signs an App Bundle with the key its store knows the app by. Without one it is left unsigned: the debug
--- key is refused by every store, and one made here would be a key nobody kept.
---@param builder sea.Builder
---@param bundle string
function signing.signBundle(builder, bundle)
	const key = getKey(builder.android)
	if key.isDebug then
		builder:warn("the App Bundle is unsigned: set the options `android.keystore`, `android.keystorePassword` and "
			.. "`android.keyAlias` to sign it for a store")
		return
	end
	const args = { "-keystore", key.keystore, "-sigalg", "SHA256withRSA", "-digestalg", "SHA-256" }
	if key.environment[STORE_PASSWORD] then
		support.append(args, { "-storepass:env", STORE_PASSWORD, "-keypass:env", KEY_PASSWORD })
	end
	support.append(args, { bundle, key.alias })
	support.run(tools.find(builder.android, "jarsigner", { "-help" }), args, { env = key.environment })
end

return signing
