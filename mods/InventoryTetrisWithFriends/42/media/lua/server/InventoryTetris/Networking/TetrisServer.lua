-- Keep these synced with TetrisClient.lua
local TETRIS_UUID = "TetrisUUID"

local WORLD_ITEM_DATA = "INVENTORYTETRIS_WorldItemData"
local WORLD_ITEM_PARTIAL = "INVENTORYTETRIS_WorldItemPartial"

local VEHICLE_ITEM_DATA = "INVENTORYTETRIS_VehicleItemData"
local VEHICLE_ITEM_PARTIAL = "INVENTORYTETRIS_VehicleItemPartial"

local validKeys = {
    [WORLD_ITEM_PARTIAL] = true,
    [VEHICLE_ITEM_PARTIAL] = true,
}

local TetrisServer = {}

local DEBUG_MP_SYNC = false

local function debugLog(...)
    if not DEBUG_MP_SYNC then
        return
    end

    local msg = "[INVENTORY_TETRISP] SERVER MP:"
    for i = 1, select("#", ...) do
        msg = msg .. " " .. tostring(select(i, ...))
    end
    print(msg)
end

local function getUuid(data)
    if type(data) ~= "table" then
        return nil
    end
    return data[TETRIS_UUID]
end

-- MP FIX (grid wipe): the server cannot detect a stale client by timestamp
-- alone - the client only ever holds server-issued timestamps, so equality is
-- the normal single-writer case. The client therefore tags every *deliberate*
-- stack removal with a signature (built the same way as ItemGrid:_stackSignature)
-- under _tetrisDroppedStacks. The server uses those tags to tell "this client
-- really removed the stack" from "this client's view is incomplete".
local DROPPED_STACKS_KEY = "_tetrisDroppedStacks"

local function stackSignature(invType, gridIndex, stack)
    return tostring(invType) .. "|" .. tostring(gridIndex) .. "|"
        .. tostring(stack and stack.x) .. ":" .. tostring(stack and stack.y) .. "|"
        .. tostring(stack and stack.isRotated == true and 1 or 0) .. "|"
        .. tostring(stack and stack.itemType)
end

local function collectDroppedSigs(data)
    local sigs = {}
    if type(data) ~= "table" then
        return sigs
    end
    local flag = data[DROPPED_STACKS_KEY]
    if type(flag) == "table" then
        for _, sig in ipairs(flag) do
            sigs[tostring(sig)] = true
        end
    end
    return sigs
end

-- MP FIX (grid wipe): merges an incoming write over the server's existing
-- copy. Stacks the server knows about but the write did not mention are kept
-- UNLESS the write explicitly flagged them as deliberate removals. Without
-- this, a client whose container view is transiently incomplete (or that
-- joined after the data was written) would wipe every other player's
-- placement data with a single refresh broadcast.
local function mergeGridData(existingData, incomingData, droppedSigs)
    local merged = {}

    -- Clone the incoming table structure (without the drop-flag control key).
    for key, value in pairs(incomingData) do
        if key ~= DROPPED_STACKS_KEY then
            merged[key] = value
        end
    end

    -- Re-insert every existing stack the incoming write did not deliberately
    -- remove, but only into a grid container that is being modified by this
    -- write. Containers absent from the incoming write keep their server copy
    -- wholesale (merged[key] never got set, so we copy it over).
    if type(existingData) == "table" then
        for invType, grids in pairs(existingData) do
            if type(grids) == "table" and merged[invType] == nil then
                merged[invType] = grids
            end
        end
    end

    -- Item IDs are the stable identity; position is not.  A normal drag changes
    -- x/y and therefore changes stackSignature.  The previous merge interpreted
    -- that as a missing old stack and reinserted it, rendering the same item in
    -- both its old and new positions.  Index every ID already present in the
    -- incoming layout so stale positions can never resurrect those items.
    local incomingItemIDs = {}
    for _, grids in pairs(merged) do
        if type(grids) == "table" then
            for _, grid in pairs(grids) do
                if type(grid) == "table" and type(grid.stacks) == "table" then
                    for _, stack in ipairs(grid.stacks) do
                        if type(stack.itemIDs) == "table" then
                            for itemID, present in pairs(stack.itemIDs) do
                                if present then incomingItemIDs[itemID] = true end
                            end
                        end
                    end
                end
            end
        end
    end

    if type(existingData) == "table" then
        for invType, grids in pairs(existingData) do
            if type(grids) == "table" and type(merged[invType]) == "table" then
                local outGrids = merged[invType]
                for gridIndex, grid in pairs(grids) do
                    -- Non-table entries are ignored: the invType level carries
                    -- a fallback "stacks" key that is not a grid container.
                    if type(grid) == "table" then
                        if type(outGrids[gridIndex]) ~= "table" then
                            -- Grid absent from this write: the client did not
                            -- have it loaded (did not open that seat/bag).
                            -- Keep the server copy wholesale or this write
                            -- wipes it.
                            outGrids[gridIndex] = grid
                        elseif type(grid.stacks) == "table" then
                            local outGrid = outGrids[gridIndex]
                            if type(outGrid.stacks) ~= "table" then
                                outGrid.stacks = {}
                            end
                            local existingSigs = {}
                            for _, stack in ipairs(outGrid.stacks) do
                                local sig = stackSignature(invType, gridIndex, stack)
                                existingSigs[sig] = true
                            end
                            for _, stack in ipairs(grid.stacks) do
                                local sig = stackSignature(invType, gridIndex, stack)
                                if not existingSigs[sig] and not droppedSigs[sig] then
                                    -- Preserve only genuinely absent items.  If
                                    -- part of an old stack moved, keeping the
                                    -- whole old stack duplicates the moved IDs.
                                    local keptIDs = {}
                                    local keptCount = 0
                                    if type(stack.itemIDs) == "table" then
                                        for itemID, present in pairs(stack.itemIDs) do
                                            if present and not incomingItemIDs[itemID] then
                                                keptIDs[itemID] = true
                                                keptCount = keptCount + 1
                                            end
                                        end
                                    end
                                    if keptCount > 0 then
                                        local preserved = {}
                                        for key, value in pairs(stack) do
                                            if key ~= "itemIDs" and key ~= "count" then
                                                preserved[key] = value
                                            end
                                        end
                                        preserved.itemIDs = keptIDs
                                        preserved.count = keptCount
                                        table.insert(outGrid.stacks, preserved)
                                        for itemID, _ in pairs(keptIDs) do
                                            incomingItemIDs[itemID] = true
                                        end
                                    end
                                end
                            end
                        end
                    end
                end
            end
        end
    end

    -- Repair payloads that were already corrupted by an older merge.  One
    -- InventoryItem ID may be represented in exactly one grid stack.  This is
    -- placement metadata only; removing a duplicate ID here never deletes the
    -- real item from its ItemContainer.
    local seenItemIDs = {}
    local invTypes = {}
    for invType, grids in pairs(merged) do
        if type(grids) == "table" then table.insert(invTypes, invType) end
    end
    table.sort(invTypes, function(a, b) return tostring(a) < tostring(b) end)

    for _, invType in ipairs(invTypes) do
        local grids = merged[invType]
        local gridKeys = {}
        for gridIndex, grid in pairs(grids) do
            if type(grid) == "table" and type(grid.stacks) == "table" then
                table.insert(gridKeys, gridIndex)
            end
        end
        table.sort(gridKeys, function(a, b) return tostring(a) < tostring(b) end)

        for _, gridIndex in ipairs(gridKeys) do
            local grid = grids[gridIndex]
            local cleanStacks = {}
            for _, stack in ipairs(grid.stacks) do
                local cleanIDs = {}
                local cleanCount = 0
                if type(stack.itemIDs) == "table" then
                    for itemID, present in pairs(stack.itemIDs) do
                        if present and not seenItemIDs[itemID] then
                            seenItemIDs[itemID] = true
                            cleanIDs[itemID] = true
                            cleanCount = cleanCount + 1
                        end
                    end
                end
                if cleanCount > 0 then
                    stack.itemIDs = cleanIDs
                    stack.count = cleanCount
                    table.insert(cleanStacks, stack)
                end
            end
            grid.stacks = cleanStacks
        end
    end

    return merged
end

-- Builds the same map-stable key as TetrisClient.getWorldContainerKey().
-- Generic IsoObject network packets use a square-list index that is not stable
-- between B42.20 clients and servers, so static-container placement data lives
-- in GlobalModData instead.
local function getWorldContainerKey(isoObject)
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

-- v1.98 migration: older releases stored every shelf/crate layout directly on
-- the IsoObject.  Those saved fields make B42.20 send ObjectModData packets
-- whose object index often does not exist on the client, producing hundreds of
-- warnings.  Move only our legacy gridContainers field into the stable global
-- store as each square loads, preserving all other mods' object data.
local function migrateLegacyWorldContainerData(square)
    if not isServer() or not square then
        return
    end

    local objects = square:getObjects()
    if not objects then
        return
    end

    local fullData = ModData.getOrCreate(WORLD_ITEM_DATA)
    for i = 0, objects:size() - 1 do
        local isoObject = objects:get(i)
        if isoObject
            and not instanceof(isoObject, "IsoWorldInventoryObject")
            and not instanceof(isoObject, "BaseVehicle") then
            local modData = isoObject:getModData()
            local legacy = modData and modData.gridContainers
            if type(legacy) == "table" then
                local key = getWorldContainerKey(isoObject)
                if key then
                    legacy[TETRIS_UUID] = key
                    local merged = mergeGridData(fullData[key], legacy, {})
                    merged.lastServerTime = getTimestampMs()
                    fullData[key] = merged

                    -- Broadcast through GlobalModData, never ObjectModData.
                    ModData.add(WORLD_ITEM_PARTIAL, merged)
                    ModData.transmit(WORLD_ITEM_PARTIAL)
                end

                -- This is the obsolete field that triggers the bad packet. The
                -- placement data has already been preserved above.
                modData.gridContainers = nil
            end
        end
    end
end

local function validateTimestamps(existingData, incomingData)
    if not existingData.lastServerTime then
        return true
    end

    if not incomingData.lastServerTime then
        return false
    end

    return incomingData.lastServerTime == existingData.lastServerTime
end

local function handlePartialData(fullKey, partialKey, incomingData)
    local uuid = getUuid(incomingData)
    if not uuid then
        debugLog("rejected partial without uuid", "partialKey=" .. tostring(partialKey))
        return
    end

    local fullData = ModData.getOrCreate(fullKey)
    local existingData = fullData[uuid]
    local accepted = false

    if not existingData or validateTimestamps(existingData, incomingData) then
        -- MP FIX (grid wipe): even on an accepted write, re-insert any existing
        -- stacks this write omitted unless they were flagged as deliberate
        -- removals. This makes the server the authority that survives a stale
        -- or partially-synced client.
        local droppedSigs = collectDroppedSigs(incomingData)
        local merged = mergeGridData(existingData, incomingData, droppedSigs)
        merged.lastServerTime = getTimestampMs()
        incomingData = merged
        accepted = true
    else
        incomingData = existingData
    end

    fullData[uuid] = incomingData
    ModData.add(partialKey, incomingData)
    ModData.transmit(partialKey)

    if accepted then
        debugLog("accepted partial", "uuid=" .. tostring(uuid), "partialKey=" .. tostring(partialKey), "time=" .. tostring(incomingData.lastServerTime))
    else
        debugLog("rejected stale partial; resent server copy", "uuid=" .. tostring(uuid), "partialKey=" .. tostring(partialKey), "time=" .. tostring(incomingData.lastServerTime))
    end
end

local function onServerReceiveGlobalModData(key, data)
    if not isServer() or not validKeys[key] then
        return
    end

    if key == WORLD_ITEM_PARTIAL then
        handlePartialData(WORLD_ITEM_DATA, WORLD_ITEM_PARTIAL, data)
        return
    end

    if key == VEHICLE_ITEM_PARTIAL then
        handlePartialData(VEHICLE_ITEM_DATA, VEHICLE_ITEM_PARTIAL, data)
        return
    end
end

Events.OnReceiveGlobalModData.Add(onServerReceiveGlobalModData)
Events.LoadGridsquare.Add(migrateLegacyWorldContainerData)

return TetrisServer
