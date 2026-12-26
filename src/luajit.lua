--- Downloads the LuaJIT builds which programs are linked with, and keeps them.
const fs = require("fs")
const path = require("path")

const support = require("sea.support")

const luajit = {}

const RELEASES = "https://github.com/lde-org/luajit/releases/download/latest/"
-- LuaJIT has no port to WebAssembly: web targets use lunajit, a compatible VM.
const WEB_RELEASES = "https://github.com/lunajit/lunajit/releases/download/nightly/"
-- The packages for the web use what the host has, and the build is only downloaded once: raise this when they
-- need a newer one.
const WEB_REVISION = 2

--- Tells which release a build is from, and when it was compared with the newest one.
const RELEASE_FILE = ".release"

---@param dir string
local function isInstalled(dir)
	return fs.exists(path.join(dir, "include", "lua.h"))
end

--- What is on its way before somebody needs it.
---@class sea.luajit.Early
---@field batch fetch.Batch
---@field request fetch.Request
---@field file string

const early = {} ---@type table<string, sea.luajit.Early> # By URL.

---@param url string
---@param file string
---@param label string
---@param onDownload fun(download: sea.Download)?
---@return string? file
---@return string err # Or what tells this release from others, if the server says that.
local function download(url, file, label, onDownload)
	---@param state "started" | "running" | "done" | "failed"
	---@param request fetch.Request?
	local function report(state, request)
		if onDownload then onDownload({ name = label, state = state, received = request?.received, total = request?.total }) end
	end

	report("started")
	const known = early[url]
	early[url] = nil
	const batch = known?.batch or require("fetch").batch()
	const request = known?.request or batch:add(url, { path = file })
	batch:pump()
	while not request.isDone do
		batch:wait(20)
		batch:pump()
		report("running", request)
	end
	if not known then batch:close() end

	const response = request.response
	report(response?.ok and "done" or "failed")
	if not response then return nil, request.error or "unknown error" end
	if not response.ok then return nil, "HTTP " .. response.status end
	return known?.file or file, response.headers.etag or response.headers["last-modified"] or "unknown"
end

--- What tells the newest release from others.
---@param url string
---@return string?
local function getRelease(url)
	const response = require("fetch")(url, { headers = { Range = "bytes=0-0" }, timeout = 10 })
	return response?.ok and (response.headers.etag or response.headers["last-modified"]) or nil
end

--- Unpacks a build beside its place, and only puts it there if it is complete.
---@param tarball string
---@param name string
---@param dir string
---@param scratch string
---@return string? err
local function extract(tarball, name, dir, scratch)
	fs.rmdir(scratch)
	fs.mkdirAll(scratch)
	const isUnpacked, err = require("archive").new(tarball):extract(scratch)
	const unpacked, old = path.join(scratch, name), path.join(scratch, "old")
	if not isUnpacked or not isInstalled(unpacked) then
		fs.rmdir(scratch)
		return "Failed to extract LuaJIT from " .. path.basename(tarball) .. ": " .. (err or "it is incomplete")
	end

	-- Programs which link with the old build right now keep the files which they have open.
	fs.move(dir, old)
	const isMoved, moveErr = fs.move(unpacked, dir)
	if not isMoved then fs.move(old, dir) end
	fs.rmdir(scratch)
	return not isMoved and "Could not move LuaJIT to " .. dir .. ": " .. tostring(moveErr) or nil
end

---@param dir string
---@param name string
---@param token string
---@return string
local function getTarball(dir, name, token) return path.join(path.dirname(dir), name .. ".tar.gz.part-" .. token) end

---@param url string
---@param name string
---@param dir string
---@param label string
---@param target sea.Target?
---@param onDownload fun(download: sea.Download)?
local function install(url, name, dir, label, target, onDownload)
	const token = support.uniqueSuffix()
	const tarball, release = download(url, getTarball(dir, name, token), label, onDownload)
	if not tarball then
		error("Failed to download LuaJIT from " .. url .. ": " .. release
			.. (target?.ios and ". If the release has no build for " .. target.name .. ", it has not been published yet" or ""), 0)
	end
	const extractErr = extract(tarball, name, dir, path.join(path.dirname(dir), name .. ".tmp-" .. token))
	fs.delete(tarball)
	if extractErr then error(extractErr, 0) end
	fs.write(path.join(dir, RELEASE_FILE), os.time() .. " " .. release)
end

--- Whether there is a newer build. That is only asked for after `maxAge`.
---@param url string
---@param dir string
---@param maxAge number # In seconds.
---@return boolean
local function isOutdated(url, dir, maxAge)
	const file = path.join(dir, RELEASE_FILE)
	const checkedAt, known = (fs.read(file) or ""):match("^(%d+) (.+)$")
	if checkedAt and os.time() - assert(tonumber(checkedAt)) < maxAge then return false end
	const newest = getRelease(url)
	-- Without a network it is not asked for again each time, either.
	if not newest or newest == known then
		fs.write(file, os.time() .. " " .. (known or "unknown"))
		return false
	end
	return true
end

---@param cacheDir string
---@param platform sea.Target | sea.Host
---@param isWeb boolean
---@return string name
---@return string dir
---@return string url
local function locate(cacheDir, platform, isWeb)
	const name = "libluajit-" .. platform.platform .. "-" .. platform.arch .. (platform.libc and "-" .. platform.libc or "")
	return name, path.join(cacheDir, isWeb and name .. "-" .. WEB_REVISION or name),
		(isWeb and WEB_RELEASES or RELEASES) .. name .. ".tar.gz"
end

--- Starts the download of a build which will be needed, if it is missing. `getPath` waits for it then.
---@param batch fetch.Batch # Whoever has it lets it go on.
---@param cacheDir string
---@param platform sea.Target | sea.Host
---@param target sea.Target? # nil for this system
function luajit.prefetch(batch, cacheDir, platform, target)
	const name, dir, url = locate(cacheDir, platform, target?.kind == "web")
	if isInstalled(dir) or early[url] then return end
	fs.mkdirAll(cacheDir)
	const file = getTarball(dir, name, support.uniqueSuffix())
	early[url] = { batch = batch, request = batch:add(url, { path = file }), file = file }
end

--- The directory of the LuaJIT build for a platform, which is downloaded if it is missing.
---@param cacheDir string
---@param platform sea.Target | sea.Host
---@param target sea.Target? # nil for this system
---@param onDownload fun(download: sea.Download)?
---@param maxAge number? # Looks for a newer build after so many seconds. Never by default.
---@return string dir
function luajit.getPath(cacheDir, platform, target, onDownload, maxAge)
	const name, dir, url = locate(cacheDir, platform, target?.kind == "web")
	const isGood = || -> isInstalled(dir) and not (maxAge and isOutdated(url, dir, maxAge))
	if isGood() then return dir end

	-- Builds run in parallel, and on a new machine they all get here at once: one downloads while the
	-- others wait.
	fs.mkdirAll(cacheDir)
	-- Older versions made a directory of the lock, and left it there when they were killed.
	if fs.isdir(dir .. ".lock") then fs.rmdir(dir .. ".lock") end
	const lock, lockErr = fs.lock(dir)
	if not lock then error(lockErr, 0) end
	local isDone, err = true, nil
	if not isGood() then
		const label = "luajit for " .. (target and target.name or platform.platform .. "-" .. platform.arch)
		isDone, err = pcall(install, url, name, dir, label, target, onDownload)
	end
	lock:unlock()
	-- An old build is better than none.
	if not isDone and not isInstalled(dir) then error(err, 0) end
	return dir
end

--- Brings all builds up to date which were downloaded before.
---@param cacheDir string
---@param onDownload fun(download: sea.Download)?
---@return string[] updated # Their names.
function luajit.update(cacheDir, onDownload)
	const updated = {} ---@type string[]
	const entries = fs.readdir(cacheDir)
	for entry in entries or || -> nil do
		const name = entry.name:gsub("%-" .. WEB_REVISION .. "$", "")
		const dir = path.join(cacheDir, entry.name)
		if name:find("^libluajit%-[%w-]+$") and isInstalled(dir) then
			const url = (name:find("wasm", 1, true) and WEB_RELEASES or RELEASES) .. name .. ".tar.gz"
			const lock = fs.lock(dir)
			if lock and isOutdated(url, dir, 0) and pcall(install, url, name, dir, name, nil, onDownload) then
				updated[#updated + 1] = name
			end
			if lock then lock:unlock() end
		end
	end
	return updated
end

--- The static libraries of a LuaJIT build.
---@param dir string
---@return string registry # liblde.a, where generated C code registers the symbols which the FFI finds
---@return string libluajit
function luajit.getLibraries(dir)
	const registry = path.join(dir, "lib", "liblde.a")
	if not fs.exists(registry) then
		-- Better than the error of the linker, which only misses `lde_sym`.
		error("The LuaJIT build in " .. dir .. " has no lib/liblde.a. Delete it, and it is downloaded again", 0)
	end
	return registry, path.join(dir, "lib", "libluajit.a")
end

return luajit
