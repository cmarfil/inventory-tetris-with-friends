-- Handles syncing of grid data between client and server for objects that do
-- not support normal modData syncing cleanly.

-- Keep these synced with TetrisServer.lua
local TETRIS_UUID = "TetrisUUID"

local WORLD_ITEM_DATA = "INVENTORYTETRIS_WorldItemData"
local WORLD_ITEM_PARTIAL = "INVENTORYTETRIS_WorldItemPartial"

local VEHICLE_ITEM_DATA = "INVENTORYTETRIS_VehicleItemData"
local VEHICLE_ITEM_PARTIAL = "INVENTORYTETRIS_VehicleItemPartial"

TetrisClient = TetrisClient or {}
TetrisClient._modDataSyncQueue = TetrisClient._modDataSyncQueue or {}
TetrisClient._pendingDroppedStacks = TetrisClient._pendingDroppedStacks or {}
TetrisClient._worldContainerKeys = TetrisClient._worldContainerKeys or {}
TetrisClient._needsUiRefresh = false
TetrisClient._lastFullRequestTime = 0

local DEBUG_MP_SYNC = false
local FULL_RESYNC_COOLDOWN_MS = 5000

local function debugLog(...)
    if not DEBUG_MP_SYNC then
        return
    end

    local msg = "[INVENTORY_TETRISP] DEBUG MP:"
    for i = 1, select("#", ...) do
        msg = msg .. " " .. tostring(select(i, ...))
    end
    print(msg)
end

local function getDataTime(data)
    if not data then
        return 0
    end
    return tonumber(data.lastServerTime) or 0
end

local function getUuid(data)
    if type(data) ~= "table" then
        return nil
    end
    return data[TETRIS_UUID]
end

local function markUiRefresh()
    TetrisClient._needsUiRefresh = true
end

-- Forward declaration is required: getMostRecentModData is defined before the
-- merge implementation.  Without this, Lua binds its call to a nil global and
-- every newer MP payload errors while an inventory is opening/refreshed.
local mergeSearchLog

local function refreshVisibleInventoryPanes()
    local playerCount = 1
    if getNumActivePlayers then
        playerCount = math.max(1, getNumActivePlayers())
    end

    for playerNum = 0, playerCount - 1 do
        local invPage = getPlayerInventory(playerNum)
        if invPage and invPage.inventoryPane and invPage.inventoryPane.refreshContainer then
            pcall(function()
                invPage.inventoryPane:refreshContainer()
            end)
        end

        local lootPage = getPlayerLoot(playerNum)
        if lootPage and lootPage.inventoryPane and lootPage.inventoryPane.refreshContainer then
            pcall(function()
                lootPage.inventoryPane:refreshContainer()
            end)
        end
    end
end

function TetrisClient.queueModDataSync(obj)
    if not obj then
        return
    end
    TetrisClient._modDataSyncQueue[obj] = true
end

-- MP FIX (grid wipe): records stack signatures the client removed on purpose
-- (grace-expired missing stacks), so the server can distinguish a deliberate
-- removal from a stale/partial write that must not overwrite other players'
-- placement data. The flags are attached to the next transmit for that object.
function TetrisClient.flagDroppedStacks(obj, sigSet)
    if not obj or not sigSet then
        return
    end

    -- Merge, not replace: several grids of the same parent container may flag
    -- signatures between two OnTick transmits, and replace-mode would drop the
    -- earlier ones.
    local pending = TetrisClient._pendingDroppedStacks[obj]
    if not pending then
        pending = {}
        TetrisClient._pendingDroppedStacks[obj] = pending
    end
    for sig, _ in pairs(sigSet) do
        pending[sig] = true
    end
end

function TetrisClient.getMostRecentModData(isoModData, isoKey, worldModData, worldKey)
    local worldData = worldModData[worldKey]
    if not worldData then
        return isoModData
    end

    local isoData = isoModData[isoKey]
    if not isoData then
        isoModData[isoKey] = worldData
        markUiRefresh()
    else
        local isoTime = getDataTime(isoData)
        local worldTime = getDataTime(worldData)

        if worldTime > isoTime then
            -- MP FIX (search revert): preserve completed searches from the local
            -- copy before the whole-table replacement, so one player's searchLog
            -- cannot be wiped by another player's stale write.
            mergeSearchLog(isoData, worldData)
            isoModData[isoKey] = worldData
            markUiRefresh()
        end
    end

    return isoModData
end

-- Merges per-player searchLog entries from fromData into toData. SearchLog
-- entries live at gridContainers[invType][gridIndex].searchLog and are keyed by
-- the searching player's uuid. Keys already present in toData are kept; missing
-- keys are carried over from fromData, so completed searches survive a
-- whole-table ModData replacement.
mergeSearchLog = function(fromData, toData)
    if type(fromData) ~= "table" or type(toData) ~= "table" then
        return
    end

    local fromContainers = fromData.gridContainers
    local toContainers = toData.gridContainers
    if type(fromContainers) ~= "table" or type(toContainers) ~= "table" then
        return
    end

    for invType, fromGrids in pairs(fromContainers) do
        if type(fromGrids) == "table" then
            local toGrids = toContainers[invType]
            if type(toGrids) == "table" then
                for gridIndex, fromGrid in pairs(fromGrids) do
                    if type(fromGrid) == "table" and type(fromGrid.searchLog) == "table" then
                        local toGrid = toGrids[gridIndex]
                        if type(toGrid) ~= "table" then
                            toGrid = {}
                            toGrids[gridIndex] = toGrid
                        end
                        if type(toGrid.searchLog) ~= "table" then
                            toGrid.searchLog = {}
                        end
                        for uuid, searched in pairs(fromGrid.searchLog) do
                            if toGrid.searchLog[uuid] == nil then
                                toGrid.searchLog[uuid] = searched
                            end
                        end
                    end
                end
            end
        end
    end
end

function TetrisClient.getInventoryContainerModData(item)
    return TetrisClient.getMostRecentModData(
        item:getModData(),
        "gridContainers",
        ModData.getOrCreate(WORLD_ITEM_DATA),
        item:getID()
    ), item:getWorldItem()
end

function TetrisClient.getVehicleModData(vehicle)
    return TetrisClient.getMostRecentModData(
        vehicle:getModData(),
        "gridContainers",
        ModData.getOrCreate(VEHICLE_ITEM_DATA),
        vehicle:getKeyId()
    ), vehicle
end

-- B42.20 generic IsoObject mod-data packets identify an object by its position
-- in the square's object list.  That index can differ between the client and a
-- co-op/dedicated server, which makes the server reject the packet as
-- "ObjectModDataPacket.parse: object is null".  Use the already-authoritative
-- GlobalModData channel for ordinary world containers as well.  The key is
-- derived from map-stable properties and an ordinal among matching sprites.
local function getWorldContainerKey(isoObject, inventory)
    local square = isoObject and isoObject:getSquare()
    if not square then
        return nil
    end

    local sprite = isoObject:getSprite()
    local spriteName = sprite and sprite:getName() or isoObject:getObjectName() or "object"
    local ordinal = 0
    local objects = square:getObjects()
    if objects then
        for i = 0, objects:size() - 1 do
            local candidate = objects:get(i)
            if candidate == isoObject then
                break
            end
            local candidateSprite = candidate and candidate:getSprite()
            local candidateName = candidateSprite and candidateSprite:getName()
                or (candidate and candidate:getObjectName()) or "object"
            if candidateName == spriteName then
                ordinal = ordinal + 1
            end
        end
    end

    return table.concat({
        "static",
        tostring(square:getX()),
        tostring(square:getY()),
        tostring(square:getZ()),
        tostring(spriteName),
        tostring(ordinal),
    }, "|")
end

function TetrisClient.getWorldContainerModData(isoObject, inventory)
    local key = getWorldContainerKey(isoObject, inventory)
    if not key then
        return isoObject:getModData(), isoObject
    end

    TetrisClient._worldContainerKeys[isoObject] = key
    return TetrisClient.getMostRecentModData(
        isoObject:getModData(),
        "gridContainers",
        ModData.getOrCreate(WORLD_ITEM_DATA),
        key
    ), isoObject
end

function TetrisClient.transmitPartialData(fullKey, partialKey, data)
    local uuid = getUuid(data)
    if not uuid then
        debugLog("blocked transmit without uuid", "partialKey=" .. tostring(partialKey))
        return
    end

    local fullData = ModData.getOrCreate(fullKey)
    fullData[uuid] = data

    ModData.add(partialKey, data)
    ModData.transmit(partialKey)
    debugLog("transmitted partial", "partialKey=" .. tostring(partialKey), "uuid=" .. tostring(uuid), "time=" .. tostring(data.lastServerTime))
end

function TetrisClient.transmitWorldInventoryObjectData(worldInvObject)
    local item = worldInvObject and worldInvObject:getItem()
    local gridData = item and item:getModData().gridContainers
    if not gridData then
        return
    end

    gridData[TETRIS_UUID] = item:getID()
    TetrisClient._attachDroppedStacks(worldInvObject, gridData)
    TetrisClient.transmitPartialData(WORLD_ITEM_DATA, WORLD_ITEM_PARTIAL, gridData)
    TetrisClient._detachDroppedStacks(worldInvObject, gridData)
end

function TetrisClient.transmitVehicleInventoryData(vehicleObj)
    local gridData = vehicleObj and vehicleObj:getModData().gridContainers
    if not gridData then
        return
    end

    gridData[TETRIS_UUID] = vehicleObj:getKeyId()
    TetrisClient._attachDroppedStacks(vehicleObj, gridData)
    TetrisClient.transmitPartialData(VEHICLE_ITEM_DATA, VEHICLE_ITEM_PARTIAL, gridData)
    TetrisClient._detachDroppedStacks(vehicleObj, gridData)
end

function TetrisClient.transmitWorldContainerData(isoObject)
    local key = isoObject and TetrisClient._worldContainerKeys[isoObject]
    local gridData = isoObject and isoObject:getModData().gridContainers
    if not key or not gridData then
        return
    end

    gridData[TETRIS_UUID] = key
    TetrisClient._attachDroppedStacks(isoObject, gridData)
    TetrisClient.transmitPartialData(WORLD_ITEM_DATA, WORLD_ITEM_PARTIAL, gridData)
    TetrisClient._detachDroppedStacks(isoObject, gridData)
end

-- MP FIX (grid wipe): injects the pending deliberate-removal signatures into
-- the transmitted table under _tetrisDroppedStacks so the server can honor
-- them as intentional instead of treating the write as a stale clobber.
local DROPPED_STACKS_KEY = "_tetrisDroppedStacks"

function TetrisClient._attachDroppedStacks(obj, gridData)
    local sigSet = TetrisClient._pendingDroppedStacks[obj]
    if not sigSet then
        return
    end
    gridData[DROPPED_STACKS_KEY] = {}
    for sig, _ in pairs(sigSet) do
        table.insert(gridData[DROPPED_STACKS_KEY], sig)
    end
    TetrisClient._pendingDroppedStacks[obj] = nil
end

function TetrisClient._detachDroppedStacks(obj, gridData)
    gridData[DROPPED_STACKS_KEY] = nil
end

local function applyFullData(fullKey, data)
    if type(data) ~= "table" then
        return
    end

    ModData.add(fullKey, data)
    markUiRefresh()
    debugLog("applied full data", fullKey)
end

local function applyPartialData(fullKey, data)
    local uuid = getUuid(data)
    if not uuid then
        debugLog("ignored partial without uuid", fullKey)
        return
    end

    local fullData = ModData.getOrCreate(fullKey)
    local existingData = fullData[uuid]

    local incomingTime = getDataTime(data)
    local existingTime = getDataTime(existingData)

    if not existingData or incomingTime >= existingTime then
        -- MP FIX (search revert): merge completed searches from the previous
        -- copy before replacing it, so concurrent writers cannot wipe each
        -- other's search state.
        mergeSearchLog(existingData, data)
        fullData[uuid] = data
        markUiRefresh()
        debugLog("applied partial", fullKey, "uuid=" .. tostring(uuid), "time=" .. tostring(incomingTime))
    else
        debugLog("ignored stale partial", fullKey, "uuid=" .. tostring(uuid), "incoming=" .. tostring(incomingTime), "existing=" .. tostring(existingTime))
    end
end

function TetrisClient.requestFullModDataResync(reason)
    if not isClient() or isServer() then
        return
    end

    local now = getTimestampMs()
    if now - (TetrisClient._lastFullRequestTime or 0) < FULL_RESYNC_COOLDOWN_MS then
        return
    end

    TetrisClient._lastFullRequestTime = now
    debugLog("requesting full resync", tostring(reason or "manual"))

    ModData.request(WORLD_ITEM_DATA)
    ModData.request(VEHICLE_ITEM_DATA)
end

if isClient() then
    Events.OnTick.Add(function()
        for obj, _ in pairs(TetrisClient._modDataSyncQueue) do
            if instanceof(obj, "IsoWorldInventoryObject") then
                TetrisClient.transmitWorldInventoryObjectData(obj)

            elseif instanceof(obj, "BaseVehicle") then
                TetrisClient.transmitVehicleInventoryData(obj)

            elseif TetrisClient._worldContainerKeys[obj] then
                TetrisClient.transmitWorldContainerData(obj)

            elseif obj.transmitModData then
                obj:transmitModData()
            end
        end

        table.wipe(TetrisClient._modDataSyncQueue)

        if TetrisClient._needsUiRefresh then
            TetrisClient._needsUiRefresh = false
            refreshVisibleInventoryPanes()
        end
    end)
end

Events.OnLoad.Add(function()
    TetrisClient.requestFullModDataResync("OnLoad")
end)

Events.OnReceiveGlobalModData.Add(function(key, data)
    if isServer() or not data then
        return
    end

    if key == WORLD_ITEM_DATA then
        applyFullData(WORLD_ITEM_DATA, data)
        return
    end

    if key == VEHICLE_ITEM_DATA then
        applyFullData(VEHICLE_ITEM_DATA, data)
        return
    end

    if key == WORLD_ITEM_PARTIAL then
        applyPartialData(WORLD_ITEM_DATA, data)
        return
    end

    if key == VEHICLE_ITEM_PARTIAL then
        applyPartialData(VEHICLE_ITEM_DATA, data)
        return
    end
end)
