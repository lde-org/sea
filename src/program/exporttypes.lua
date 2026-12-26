--- The types which exported functions of a shared library can have.

const exporttypes = {}

---@class sea.ExportType
---@field c string # C spelling
---@field push string? # C statement pushing argument `%s`; nil for return-only types
---@field pull string? # C expression converting the result at the stack top; nil for void

---@type table<string, sea.ExportType>
const all = {
	void = { c = "void" },
	bool = { c = "bool", push = "lua_pushboolean(L, %s)", pull = "lua_toboolean(L, -1) != 0" },
	i8 = { c = "int8_t", push = "lua_pushinteger(L, %s)", pull = "(int8_t)lua_tointeger(L, -1)" },
	i16 = { c = "int16_t", push = "lua_pushinteger(L, %s)", pull = "(int16_t)lua_tointeger(L, -1)" },
	i32 = { c = "int32_t", push = "lua_pushinteger(L, %s)", pull = "(int32_t)lua_tointeger(L, -1)" },
	i64 = { c = "int64_t", push = "lde_push_i64(L, %s)", pull = "lde_to_i64(L, -1)" },
	u8 = { c = "uint8_t", push = "lua_pushinteger(L, %s)", pull = "(uint8_t)lua_tointeger(L, -1)" },
	u16 = { c = "uint16_t", push = "lua_pushinteger(L, %s)", pull = "(uint16_t)lua_tointeger(L, -1)" },
	u32 = { c = "uint32_t", push = "lua_pushinteger(L, %s)", pull = "(uint32_t)lua_tointeger(L, -1)" },
	u64 = { c = "uint64_t", push = "lde_push_u64(L, %s)", pull = "lde_to_u64(L, -1)" },
	f32 = { c = "float", push = "lua_pushnumber(L, %s)", pull = "(float)lua_tonumber(L, -1)" },
	f64 = { c = "double", push = "lua_pushnumber(L, %s)", pull = "lua_tonumber(L, -1)" },
	string = { c = "const char*", push = "lua_pushstring(L, %s)", pull = "lua_tostring(L, -1)" },
	ptr = { c = "void*", push = "lua_pushlightuserdata(L, %s)", pull = "lde_to_ptr(L, -1)" },
}

---@type table<string, string>
const ALIASES = {
	int8_t = "i8",
	int16_t = "i16",
	int32_t = "i32",
	int64_t = "i64",
	uint8_t = "u8",
	uint16_t = "u16",
	uint32_t = "u32",
	uint64_t = "u64",
	float = "f32",
	double = "f64",
	["void*"] = "ptr",
}

--- Canonical name of an export type, or nil when it is not in the allowed set.
---@param name string
---@return string?
function exporttypes.resolve(name)
	if all[name] then return name end
	return ALIASES[name]
end

--- The C spelling of a type, and how it goes to Lua and back.
---@param name string # a canonical name
---@return sea.ExportType
function exporttypes.get(name)
	return all[name] or error("unknown type '" .. name .. "' of an export", 0)
end

return exporttypes
