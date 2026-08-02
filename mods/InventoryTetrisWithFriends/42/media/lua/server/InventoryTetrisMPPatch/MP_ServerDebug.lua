-- Inventory Tetris MP Patch - Server Debug
-- Default: OFF. When false, this file exits before installing hooks/events/requires.

local DEBUG_INVENTORY_TETRIS_MP_SERVER = false

if not DEBUG_INVENTORY_TETRIS_MP_SERVER then
    return
end

if not isServer() or isClient() then
    return
end

local TAG = "[InventoryTetrisMPPatch][ServerDebug]"
local DEBUG_PLAYER_SCAN_MS = 5000
local DEBUG_LOG_PLAYER_STATUS_ALWAYS = false
local DEBUG_LOG_CONTAINER_COUNTS_ON_NIL_SQUARE = true
local lastPlayerScan = 0

local WATCH_KEYS = {
    INVENTORYTETRIS_WorldItemData = true,
    INVENTORYTETRIS_WorldItemPartial = true,
    INVENTORYTETRIS_VehicleItemData = true,
    INVENTORYTETRIS_VehicleItemPartial = true,
}

local function text(value)
    if value == nil then return "nil" end
    return tostring(value)
end

local function safeCall(defaultValue, callback)
    local ok, result = pcall(callback)
    if ok then return result end
    return defaultValue
end

local function countTableShallow(tbl, maxCount)
    if type(tbl) ~= "table" then return 0 end
    local count = 0
    for _ in pairs(tbl) do
        count = count + 1
        if maxCount and count >= maxCount then return count end
    end
    return count
end

local function debugPrint(...)
    local msg = TAG
    for i = 1, select("#", ...) do
        msg = msg .. " " .. text(select(i, ...))
    end
    print(msg)
end

local function getPlayerUsername(playerObj)
    if not playerObj then return "nil" end
    return safeCall("unknown", function()
        if playerObj.getUsername then return playerObj:getUsername() end
        return tostring(playerObj)
    end)
end

local function getPlayerOnlineId(playerObj)
    if not playerObj then return "nil" end
    return safeCall("unknown", function()
        if playerObj.getOnlineID then return playerObj:getOnlineID() end
        return "no-online-id"
    end)
end

local function getPlayerSquareText(playerObj)
    if not playerObj then return "nil-player" end
    local square = safeCall(nil, function() return playerObj:getSquare() end)
    if not square then return "nil-square" end
    return text(safeCall("?", function() return square:getX() end))
        .. "," .. text(safeCall("?", function() return square:getY() end))
        .. "," .. text(safeCall("?", function() return square:getZ() end))
end

local function getInventorySummary(playerObj)
    if not playerObj then return "nil-player" end
    local inv = safeCall(nil, function() return playerObj:getInventory() end)
    if not inv then return "nil-main-inv" end

    local mainCount = safeCall("?", function() return inv:getItems():size() end)
    local containers = 0
    local totalNestedItems = 0

    safeCall(nil, function()
        local items = inv:getItems()
        for i = 0, items:size() - 1 do
            local item = items:get(i)
            if item and item.IsInventoryContainer and item:IsInventoryContainer() then
                containers = containers + 1
                local c = item:getInventory()
                if c and c.getItems then totalNestedItems = totalNestedItems + c:getItems():size() end
            end
        end
    end)

    return "mainItems=" .. text(mainCount) .. " carriedContainers=" .. text(containers) .. " nestedItems=" .. text(totalNestedItems)
end

local function summarizeGridData(data)
    if type(data) ~= "table" then return "dataType=" .. type(data) end
    return "shallowKeys=" .. text(countTableShallow(data, 10000)) .. " lastServerTime=" .. text(data.lastServerTime)
end

local function onReceiveGlobalModDataDebug(key, data)
    if not WATCH_KEYS[key] then return end
    debugPrint("GlobalModData", "key=" .. text(key), summarizeGridData(data))
end

local function scanPlayers()
    local now = getTimestampMs()
    if now - lastPlayerScan < DEBUG_PLAYER_SCAN_MS then return end
    lastPlayerScan = now

    local players = safeCall(nil, function() return getOnlinePlayers() end)
    if not players then
        debugPrint("PlayerScan", "no-online-player-list")
        return
    end

    for i = 0, players:size() - 1 do
        local playerObj = players:get(i)
        local squareText = getPlayerSquareText(playerObj)
        local shouldLog = DEBUG_LOG_PLAYER_STATUS_ALWAYS or squareText == "nil-square"
        if shouldLog then
            local line = {
                "Player",
                "username=" .. getPlayerUsername(playerObj),
                "onlineId=" .. getPlayerOnlineId(playerObj),
                "square=" .. squareText,
            }
            if squareText == "nil-square" and DEBUG_LOG_CONTAINER_COUNTS_ON_NIL_SQUARE then
                table.insert(line, getInventorySummary(playerObj))
            end
            debugPrint(unpack(line))
        end
    end
end

Events.OnReceiveGlobalModData.Add(onReceiveGlobalModDataDebug)
Events.OnTick.Add(scanPlayers)
debugPrint("installed=true", "playerScanMs=" .. text(DEBUG_PLAYER_SCAN_MS))
