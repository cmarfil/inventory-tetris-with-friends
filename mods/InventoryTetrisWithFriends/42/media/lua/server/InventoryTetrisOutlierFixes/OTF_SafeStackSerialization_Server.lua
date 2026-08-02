-- Inventory Tetris: Outlier Fixes
-- Safe Stack Serialization Fix - Dedicated server side
--
-- This keeps Inventory Tetris GlobalModData sync tables plain before the server stores/transmits them.
-- It is intentionally limited to Inventory Tetris ModData keys.

if not isServer() or isClient() then
    return
end

local PATCH_TAG = "[InventoryTetrisOutlierFixes][SafeStackSerialization][Server]"
local DEBUG_OTF_SAFE_STACK_SERVER = false

local WATCH_MODDATA_KEYS = {
    ["INVENTORYTETRIS_WorldItemData"] = true,
    ["INVENTORYTETRIS_WorldItemPartial"] = true,
    ["INVENTORYTETRIS_VehicleItemData"] = true,
    ["INVENTORYTETRIS_VehicleItemPartial"] = true,
}

local STACK_ALLOWED_KEYS = {
    itemIDs = true,
    count = true,
    x = true,
    y = true,
    isRotated = true,
    itemType = true,
    category = true,
}

local function debugLog(...)
    if not DEBUG_OTF_SAFE_STACK_SERVER then
        return
    end

    local msg = PATCH_TAG
    for i = 1, select("#", ...) do
        msg = msg .. " " .. tostring(select(i, ...))
    end
    print(msg)
end

local function safeCall(defaultValue, callback)
    local ok, result = pcall(callback)
    if ok then
        return result
    end
    return defaultValue
end

local function looksLikeStack(tbl)
    return type(tbl) == "table"
        and type(tbl.itemIDs) == "table"
        and (tbl.count ~= nil or tbl.x ~= nil or tbl.y ~= nil or tbl.itemType ~= nil or tbl.category ~= nil)
end

local function sanitizeItemIDs(itemIDs)
    if type(itemIDs) ~= "table" then
        return {}, 0
    end

    local clean = {}
    local count = 0

    for itemID, value in pairs(itemIDs) do
        local normalizedId = tonumber(itemID)
        if normalizedId and type(value) ~= "table" and type(value) ~= "function" and type(value) ~= "userdata" and type(value) ~= "thread" then
            if not clean[normalizedId] then
                clean[normalizedId] = true
                count = count + 1
            end
        end
    end

    return clean, count
end

local function sanitizeStack(stack)
    if type(stack) ~= "table" then
        return false
    end

    local changed = false

    for key, _ in pairs(stack) do
        if not STACK_ALLOWED_KEYS[key] then
            stack[key] = nil
            changed = true
        end
    end

    local cleanIDs, cleanCount = sanitizeItemIDs(stack.itemIDs)
    stack.itemIDs = cleanIDs

    if type(stack.count) ~= "number" or stack.count < 0 or stack.count ~= cleanCount then
        stack.count = cleanCount
        changed = true
    end

    stack.x = tonumber(stack.x) or 0
    stack.y = tonumber(stack.y) or 0
    stack.isRotated = stack.isRotated == true

    if stack.itemType ~= nil then
        stack.itemType = tostring(stack.itemType)
    end

    if stack.category ~= nil then
        stack.category = tostring(stack.category)
    end

    return changed
end

local function sanitizeGridData(data, seen, depth)
    if type(data) ~= "table" then
        return false
    end

    seen = seen or {}
    depth = depth or 0

    if seen[data] then
        return false
    end
    seen[data] = true

    if depth > 12 then
        return false
    end

    local changed = false

    if looksLikeStack(data) then
        return sanitizeStack(data)
    end

    if type(data.stacks) == "table" then
        for _, stack in pairs(data.stacks) do
            if looksLikeStack(stack) then
                if sanitizeStack(stack) then
                    changed = true
                end
            end
        end
    end

    for key, value in pairs(data) do
        if key ~= "itemIDs" and type(value) == "table" then
            if sanitizeGridData(value, seen, depth + 1) then
                changed = true
            end
        end
    end

    return changed
end

local function installModDataPatch()
    if type(ModData) ~= "table" then
        print(PATCH_TAG .. " installed=false reason=ModData-missing")
        return
    end

    if ModData.__OutlierFixesSafeStackServerInstalled then
        return
    end
    ModData.__OutlierFixesSafeStackServerInstalled = true

    local originalAdd = ModData.add
    local originalTransmit = ModData.transmit

    if type(originalAdd) == "function" then
        ModData.add = function(key, data, ...)
            if WATCH_MODDATA_KEYS[key] then
                sanitizeGridData(data)
                debugLog("sanitized-before-add", tostring(key))
            end
            return originalAdd(key, data, ...)
        end
    end

    if type(originalTransmit) == "function" then
        ModData.transmit = function(key, ...)
            if WATCH_MODDATA_KEYS[key] and ModData.get then
                sanitizeGridData(safeCall(nil, function() return ModData.get(key) end))
                debugLog("sanitized-before-transmit", tostring(key))
            end
            return originalTransmit(key, ...)
        end
    end

    Events.OnReceiveGlobalModData.Add(function(key, data)
        if WATCH_MODDATA_KEYS[key] then
            sanitizeGridData(data)
            debugLog("sanitized-on-receive", tostring(key))
        end
    end)

    print(PATCH_TAG .. " installed=true fix=safe-stack-serialization scope=server")
end

installModDataPatch()
