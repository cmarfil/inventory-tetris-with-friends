-- Inventory Tetris: Outlier Fixes
-- Safe Stack Serialization Fix - Client/SP side
--
-- Purpose:
-- - Fix rare StackOverflowError / KahluaTableImpl.save recursion caused by live objects
--   accidentally being stored inside Inventory Tetris persistent stack data.
-- - Keep the fix narrow: only scrub Inventory Tetris stack/grid data and patch the small
--   places that write unsafe runtime references.
--
-- This is not a debug file. The fix is active when the addon is enabled.
-- DEBUG_OTF_SAFE_STACK only controls optional console details.

local PATCH_TAG = "[InventoryTetrisOutlierFixes][SafeStackSerialization]"
local DEBUG_OTF_SAFE_STACK = false

local function debugLog(...)
    if not DEBUG_OTF_SAFE_STACK then
        return
    end

    local msg = PATCH_TAG
    for i = 1, select("#", ...) do
        msg = msg .. " " .. tostring(select(i, ...))
    end
    print(msg)
end

local function warnLog(...)
    local msg = PATCH_TAG .. " WARNING"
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
        if normalizedId and (value == true or value == 1 or value == "true") then
            if not clean[normalizedId] then
                clean[normalizedId] = true
                count = count + 1
            end
        elseif normalizedId and type(value) ~= "table" and type(value) ~= "function" and type(value) ~= "userdata" and type(value) ~= "thread" then
            -- Old saves should only use boolean true. If a primitive slipped in, keep the ID but normalize it.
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
    if stack.itemIDs ~= cleanIDs then
        stack.itemIDs = cleanIDs
        changed = true
    end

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

local function sanitizeModDataTable(modData)
    if type(modData) ~= "table" then
        return false
    end

    -- Keep this intentionally narrow. Parent/player/object ModData can contain other mods' data.
    -- Inventory Tetris saved grid data is stored under gridContainers on parent ModData.
    if type(modData.gridContainers) == "table" then
        return sanitizeGridData(modData.gridContainers)
    end

    return false
end

local function sanitizeRelevantObjectModData(obj)
    if not obj then
        return false
    end

    local changed = false

    -- World inventory object grid data lives on the contained item, not always the IsoWorldInventoryObject itself.
    if instanceof and instanceof(obj, "IsoWorldInventoryObject") then
        local item = safeCall(nil, function() return obj:getItem() end)
        if item and item.getModData then
            if sanitizeModDataTable(item:getModData()) then
                changed = true
            end
        end
    end

    if obj.getModData then
        if sanitizeModDataTable(safeCall(nil, function() return obj:getModData() end)) then
            changed = true
        end
    end

    return changed
end

local function installItemStackPatch()
    local okStack, ItemStack = pcall(require, "InventoryTetris/Model/ItemStack")
    if not okStack or type(ItemStack) ~= "table" then
        warnLog("ItemStack patch skipped: require failed")
        return false
    end

    if ItemStack.__OutlierFixesSafeStackInstalled then
        return true
    end
    ItemStack.__OutlierFixesSafeStackInstalled = true

    local originalAddItem = ItemStack.addItem
    local originalRemoveItem = ItemStack.removeItem

    ItemStack.getFrontItem = function(stack, inventory)
        sanitizeStack(stack)

        if type(stack) ~= "table" or type(stack.itemIDs) ~= "table" or not inventory or not inventory.getItemWithID then
            return nil
        end

        for itemID, _ in pairs(stack.itemIDs) do
            local item = safeCall(nil, function()
                return inventory:getItemWithID(tonumber(itemID) or itemID)
            end)

            if item then
                return item
            end
        end

        return nil
    end

    if type(originalAddItem) == "function" then
        ItemStack.addItem = function(stack, item)
            sanitizeStack(stack)
            local result = originalAddItem(stack, item)
            sanitizeStack(stack)
            return result
        end
    end

    if type(originalRemoveItem) == "function" then
        ItemStack.removeItem = function(stack, item)
            sanitizeStack(stack)
            local result = originalRemoveItem(stack, item)
            sanitizeStack(stack)
            return result
        end
    end

    debugLog("ItemStack patch installed")
    return true
end

local function installItemGridPatch()
    local okGrid, ItemGrid = pcall(require, "InventoryTetris/Model/ItemGrid")
    if not okGrid or type(ItemGrid) ~= "table" then
        warnLog("ItemGrid patch skipped: require failed")
        return false
    end

    if ItemGrid.__OutlierFixesSafeStackInstalled then
        return true
    end
    ItemGrid.__OutlierFixesSafeStackInstalled = true

    local originalGetSavedGridData = ItemGrid._getSavedGridData
    local originalValidateStackList = ItemGrid._validateStackList
    local originalSendModData = ItemGrid._sendModData

    if type(originalGetSavedGridData) == "function" then
        ItemGrid._getSavedGridData = function(self, ...)
            local gridData, parent = originalGetSavedGridData(self, ...)
            sanitizeGridData(gridData)
            return gridData, parent
        end
    end

    if type(originalValidateStackList) == "function" then
        ItemGrid._validateStackList = function(self, stacks, skipBounds)
            sanitizeGridData({ stacks = stacks })
            local result = originalValidateStackList(self, stacks, skipBounds)
            sanitizeGridData({ stacks = result })
            return result
        end
    end

    -- This replaces the one method in the live mod that wrote stack.inventory = self.inventory.
    -- The saved stack must stay plain serialized data, not hold the live ItemContainer object.
    ItemGrid._insertStack_premade = function(self, stack, x, y, isRotated)
        sanitizeStack(stack)

        stack.x = tonumber(x) or 0
        stack.y = tonumber(y) or 0
        stack.isRotated = isRotated == true

        table.insert(self.persistentData.stacks, stack)
        self:_rebuildStackMap()
        self:_sendModData()
    end

    if type(originalSendModData) == "function" then
        ItemGrid._sendModData = function(self, ...)
            sanitizeGridData(self and self.persistentData)

            if self and self._getParentModData then
                local modData, parent = safeCall(nil, function()
                    local md, p = self:_getParentModData()
                    return { md, p }
                end)

                if type(modData) == "table" then
                    sanitizeModDataTable(modData[1])
                    sanitizeRelevantObjectModData(modData[2])
                end
            end

            return originalSendModData(self, ...)
        end
    end

    debugLog("ItemGrid patch installed")
    return true
end

local function installTetrisClientPatch()
    pcall(require, "InventoryTetris/Networking/TetrisClient")

    if type(TetrisClient) ~= "table" then
        debugLog("TetrisClient patch skipped: TetrisClient not present")
        return false
    end

    if TetrisClient.__OutlierFixesSafeStackInstalled then
        return true
    end
    TetrisClient.__OutlierFixesSafeStackInstalled = true

    local originalQueueModDataSync = TetrisClient.queueModDataSync
    local originalTransmitPartialData = TetrisClient.transmitPartialData
    local originalTransmitWorldInventoryObjectData = TetrisClient.transmitWorldInventoryObjectData
    local originalTransmitVehicleInventoryData = TetrisClient.transmitVehicleInventoryData

    if type(originalQueueModDataSync) == "function" then
        TetrisClient.queueModDataSync = function(obj, ...)
            sanitizeRelevantObjectModData(obj)
            return originalQueueModDataSync(obj, ...)
        end
    end

    if type(originalTransmitPartialData) == "function" then
        TetrisClient.transmitPartialData = function(fullKey, partialKey, data, ...)
            sanitizeGridData(data)
            return originalTransmitPartialData(fullKey, partialKey, data, ...)
        end
    end

    if type(originalTransmitWorldInventoryObjectData) == "function" then
        TetrisClient.transmitWorldInventoryObjectData = function(worldInvObject, ...)
            sanitizeRelevantObjectModData(worldInvObject)
            return originalTransmitWorldInventoryObjectData(worldInvObject, ...)
        end
    end

    if type(originalTransmitVehicleInventoryData) == "function" then
        TetrisClient.transmitVehicleInventoryData = function(vehicleObj, ...)
            sanitizeRelevantObjectModData(vehicleObj)
            return originalTransmitVehicleInventoryData(vehicleObj, ...)
        end
    end

    if type(TetrisClient._modDataSyncQueue) == "table" then
        for obj, _ in pairs(TetrisClient._modDataSyncQueue) do
            sanitizeRelevantObjectModData(obj)
        end
    end

    debugLog("TetrisClient patch installed")
    return true
end

local function installModDataKeyPatch()
    if type(ModData) ~= "table" then
        return false
    end

    if ModData.__OutlierFixesSafeStackInstalled then
        return true
    end
    ModData.__OutlierFixesSafeStackInstalled = true

    local originalAdd = ModData.add
    local originalTransmit = ModData.transmit

    if type(originalAdd) == "function" then
        ModData.add = function(key, data, ...)
            if WATCH_MODDATA_KEYS[key] then
                sanitizeGridData(data)
            end
            return originalAdd(key, data, ...)
        end
    end

    if type(originalTransmit) == "function" then
        ModData.transmit = function(key, ...)
            if WATCH_MODDATA_KEYS[key] and ModData.get then
                sanitizeGridData(safeCall(nil, function() return ModData.get(key) end))
            end
            return originalTransmit(key, ...)
        end
    end

    debugLog("ModData key patch installed")
    return true
end

installItemStackPatch()
installItemGridPatch()
installTetrisClientPatch()
installModDataKeyPatch()

print(PATCH_TAG .. " installed=true fix=safe-stack-serialization scope=client-sp")
