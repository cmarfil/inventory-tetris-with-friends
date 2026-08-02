-- Inventory Tetris MP Patch v3
-- Multiplayer-only throttled overflow recovery for GridAutoDropSystem.
--
-- Goals:
-- - Stop bulk-created small items from locking the player in hand-waving animation.
-- - Reduce server load and transaction bursts after opening boxes of nails/ammo.
-- - Let overflow clear itself when there is room in the player's main inventory grid.
-- - Avoid the risky auto-transfer storm into backpacks/keyrings/floor/hands.
--
-- Behavior:
-- - Auto-positions overflow items inside the container they already occupy.
-- - If that fails and the item is not already in main inventory, queues a SMALL number
--   of transfers back to the player's main inventory, but only if the main Tetris grid
--   can fit the item.
-- - If main inventory has no grid slot, the item remains in overflow and retries later.

if not isClient() or isServer() then
    return
end

require("TimedActions/ISInventoryTransferAction")

local PATCH_TAG = "[InventoryTetrisMPPatch][AutoDropSafeV3]"

local DEBUG_MP_AUTODROP = false

-- Main tuning. 25 handles nail/ammo bursts without trying to clean 100+ items at once.
local MP_OVERFLOW_ITEMS_PER_PASS = 25
local MP_OVERFLOW_PASS_DELAY_TICKS = 10
local MP_POST_ACTION_CLEAR_DELAY_TICKS = 15

-- Main-inventory fallback. This is intentionally NOT backpack fallback.
-- It only moves overflow items back to the player's main inventory when the main grid can fit them.
local MP_ENABLE_MAIN_INVENTORY_FALLBACK = true
local MP_MAIN_INVENTORY_TRANSFERS_PER_PASS = 5
local MP_MAIN_TRANSFER_TIME = 1

-- If a container/main inventory is full, do not hammer it every tick.
local MP_QUICK_RETRY_ATTEMPTS = 3
local MP_SLOW_RETRY_TICKS = 300

local okGrid, ItemContainerGrid = pcall(require, "InventoryTetris/Model/ItemContainerGrid")
local okDrop, GridAutoDropSystem = pcall(require, "InventoryTetris/System/GridAutoDropSystem")

if not okGrid or not ItemContainerGrid or not okDrop or not GridAutoDropSystem then
    print(PATCH_TAG .. " install-failed=true reason=missing-inventory-tetris-requires")
    return
end

if GridAutoDropSystem.__InventoryTetrisMPPatch_AutoDropSafeV3Installed then
    return
end

GridAutoDropSystem.__InventoryTetrisMPPatch_AutoDropSafeV3Installed = true

local originalProcessQueues = GridAutoDropSystem._processQueues

local TickCounter = 0
local PendingByPlayer = {}

local function debugLog(...)
    if not DEBUG_MP_AUTODROP then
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

local function getItemName(item)
    if not item then return "nil" end
    if item.getFullType then
        return safeCall(tostring(item), function() return tostring(item:getFullType()) end)
    end
    return tostring(item)
end

local function getItemId(item)
    if not item then return "nil" end
    if item.getID then
        return safeCall("unknown", function() return tostring(item:getID()) end)
    end
    return "no-id"
end

local function getPlayerSquare(playerObj)
    if not playerObj or not playerObj.getSquare then return nil end
    return safeCall(nil, function() return playerObj:getSquare() end)
end

local function isTimedActionQueueBusy(playerObj)
    if not playerObj then return true end
    local queueObj = safeCall(nil, function()
        return ISTimedActionQueue.getTimedActionQueue(playerObj)
    end)
    if not queueObj then return true end
    if safeCall(nil, function() return queueObj.current end) ~= nil then return true end
    return safeCall(1, function() return #queueObj.queue end) > 0
end

local function isHotbarAttached(playerObj, item)
    if not playerObj or not item then return false end

    if item.getAttachedSlot then
        local slot = safeCall(nil, function() return item:getAttachedSlot() end)
        if slot and slot > -1 then return true end
    end

    if item.getAttachedToModel then
        local model = safeCall(nil, function() return item:getAttachedToModel() end)
        if model then return true end
    end

    if playerObj.isAttachedItem and safeCall(false, function() return playerObj:isAttachedItem(item) end) then
        return true
    end

    local hotbar = getPlayerHotbar and getPlayerHotbar(playerObj:getPlayerNum()) or nil
    if hotbar and hotbar.isInHotbar and safeCall(false, function() return hotbar:isInHotbar(item) end) then
        return true
    end

    return false
end

local function isEquippedWornOrAttached(playerObj, item)
    if not playerObj or not item then return false end

    if item.isEquipped and safeCall(false, function() return item:isEquipped() end) then
        return true
    end

    if isHotbarAttached(playerObj, item) then
        return true
    end

    local wornItems = safeCall(nil, function() return playerObj:getWornItems() end)
    if wornItems then
        for i = 0, wornItems:size() - 1 do
            local wornItem = safeCall(nil, function() return wornItems:get(i):getItem() end)
            if wornItem == item then return true end
        end
    end

    return false
end

local function getPlayerState(playerNum)
    local state = PendingByPlayer[playerNum]
    if not state then
        state = {
            items = {},
            itemOrder = {},
            lastBusyTick = TickCounter,
            nextPassTick = 0,
        }
        PendingByPlayer[playerNum] = state
    end
    return state
end

local function enqueueItem(playerNum, item, reason)
    if not item then return false end

    local state = getPlayerState(playerNum)
    local entry = state.items[item]

    if not entry then
        entry = {
            item = item,
            attempts = 0,
            nextTryTick = TickCounter,
            firstSeenTick = TickCounter,
            lastReason = reason or "unknown",
        }
        state.items[item] = entry
        table.insert(state.itemOrder, entry)
    else
        entry.lastReason = reason or entry.lastReason
        if entry.nextTryTick > TickCounter + MP_OVERFLOW_PASS_DELAY_TICKS then
            entry.nextTryTick = TickCounter + MP_OVERFLOW_PASS_DELAY_TICKS
        end
    end

    return true
end

local function removeEntry(state, entry)
    if not state or not entry then return end
    state.items[entry.item] = nil
    entry.removed = true
end

local function pruneOrderList(state)
    if not state or #state.itemOrder == 0 then return end
    local writeIndex = 1
    for readIndex = 1, #state.itemOrder do
        local entry = state.itemOrder[readIndex]
        if entry and not entry.removed and state.items[entry.item] == entry then
            state.itemOrder[writeIndex] = entry
            writeIndex = writeIndex + 1
        end
    end
    for i = writeIndex, #state.itemOrder do
        state.itemOrder[i] = nil
    end
end

local function queueSize(state)
    local count = 0
    if not state then return 0 end
    for _, entry in pairs(state.items) do
        if entry and not entry.removed then count = count + 1 end
    end
    return count
end

local function collectUnpositionedSets()
    if not ItemContainerGrid._unpositionedItemSetsByPlayer then return end

    for playerNum, itemSet in pairs(ItemContainerGrid._unpositionedItemSetsByPlayer) do
        local playerObj = getSpecificPlayer(playerNum)
        for item, _ in pairs(itemSet) do
            if item and (not playerObj or not isEquippedWornOrAttached(playerObj, item)) then
                enqueueItem(playerNum, item, "unpositioned-set")
            end
        end
        ItemContainerGrid._unpositionedItemSetsByPlayer[playerNum] = {}
    end
end

local function collectLegacyDropQueues()
    if not GridAutoDropSystem._dropQueues then
        GridAutoDropSystem._dropQueues = {}
        return
    end

    for playerNum, itemMap in pairs(GridAutoDropSystem._dropQueues) do
        local playerObj = getSpecificPlayer(playerNum)
        for item, _ in pairs(itemMap) do
            if item and (not playerObj or not isEquippedWornOrAttached(playerObj, item)) then
                enqueueItem(playerNum, item, "legacy-drop-queue")
            end
        end
        GridAutoDropSystem._dropQueues[playerNum] = nil
    end
end

local function getCurrentContainer(item)
    if not item or not item.getContainer then return nil end
    return safeCall(nil, function() return item:getContainer() end)
end

local function getContainerGrid(container, playerNum, gridCache)
    if not container then return nil end
    if gridCache[container] then return gridCache[container] end
    local grid = safeCall(nil, function() return ItemContainerGrid.GetOrCreate(container, playerNum) end)
    gridCache[container] = grid
    return grid
end

local function tryAutoPositionCurrentContainer(playerObj, playerNum, item, gridCache)
    if not playerObj or not item then return "gone" end
    if isEquippedWornOrAttached(playerObj, item) then return "equipped-or-attached" end

    local currentContainer = getCurrentContainer(item)
    if not currentContainer then return "no-current-container" end

    local containerGrid = getContainerGrid(currentContainer, playerNum, gridCache)
    if not containerGrid then return "no-container-grid" end

    local existingStack = safeCall(nil, function() return containerGrid:findStackByItem(item) end)
    if existingStack then return "already-positioned" end

    local canAdd = safeCall(false, function() return containerGrid:canAddItem(item) end)
    if not canAdd then
        local mainInv = safeCall(nil, function() return playerObj:getInventory() end)
        if currentContainer == mainInv then return "no-space-main-inventory" end
        return "no-space-current-container"
    end

    local isDisorganized = safeCall(false, function() return playerObj:hasTrait(CharacterTrait.DISORGANIZED) end)
    local placed = safeCall(false, function() return containerGrid:autoPositionItem(item, isDisorganized) end)
    if placed then return "positioned" end
    return "auto-position-failed"
end

local function mainInventoryCanFit(playerObj, playerNum, item, gridCache)
    if not playerObj or not item then return false, nil end
    local mainInv = safeCall(nil, function() return playerObj:getInventory() end)
    if not mainInv then return false, nil end

    local mainGrid = getContainerGrid(mainInv, playerNum, gridCache)
    if not mainGrid then return false, mainInv end

    local canAdd = safeCall(false, function() return mainGrid:canAddItem(item) end)
    if not canAdd then return false, mainInv end

    return true, mainInv
end

local function safeQueueAction(action, reason, item)
    if not action then return false end

    if action.isValid then
        local okValid, validOrErr = pcall(function() return action:isValid() end)
        if not okValid then
            warnLog("action-validation-error", "reason=" .. tostring(reason), "item=" .. getItemName(item), tostring(validOrErr))
            return false
        end
        if validOrErr ~= true then
            debugLog("action-invalid", "reason=" .. tostring(reason), "item=" .. getItemName(item))
            return false
        end
    end

    local okQueue, err = pcall(function() ISTimedActionQueue.add(action) end)
    if not okQueue then
        warnLog("queue-action-error", "reason=" .. tostring(reason), "item=" .. getItemName(item), tostring(err))
        return false
    end

    return true
end

local function tryQueueMainInventoryTransfer(playerObj, playerNum, item, gridCache)
    if not MP_ENABLE_MAIN_INVENTORY_FALLBACK then return "main-fallback-disabled" end
    if not playerObj or not item then return "gone" end
    if isEquippedWornOrAttached(playerObj, item) then return "equipped-or-attached" end

    local currentContainer = getCurrentContainer(item)
    if not currentContainer then return "no-current-container" end

    local canFitMain, mainInv = mainInventoryCanFit(playerObj, playerNum, item, gridCache)
    if not mainInv then return "no-main-inventory" end

    -- If it is already in main inventory, the only safe operation is same-container auto-position.
    -- If that failed, main inventory is full or cannot fit this item right now.
    if currentContainer == mainInv then
        if canFitMain then return "main-current-auto-position-pending" end
        return "main-inventory-full"
    end

    if not canFitMain then
        return "main-inventory-full"
    end

    local transfer = ISInventoryTransferAction:new(playerObj, item, currentContainer, mainInv, MP_MAIN_TRANSFER_TIME)
    transfer.enforceTetrisRules = true
    transfer.preventMerge = true

    if safeQueueAction(transfer, "safe-transfer-to-main-inventory", item) then
        return "queued-main-inventory-transfer"
    end

    return "main-transfer-queue-failed"
end

local function rescheduleEntry(entry, result)
    if not entry or entry.removed then return end
    entry.attempts = (entry.attempts or 0) + 1
    entry.lastReason = result

    if entry.attempts <= MP_QUICK_RETRY_ATTEMPTS then
        entry.nextTryTick = TickCounter + MP_OVERFLOW_PASS_DELAY_TICKS
    else
        entry.nextTryTick = TickCounter + MP_SLOW_RETRY_TICKS
    end
end

local function isDoneResult(result)
    return result == "positioned"
        or result == "already-positioned"
        or result == "queued-main-inventory-transfer"
        or result == "gone"
        or result == "no-current-container"
        or result == "equipped-or-attached"
end

local function processPlayerQueue(playerNum, state)
    local playerObj = getSpecificPlayer(playerNum)
    if not playerObj or playerObj:isDead() then
        PendingByPlayer[playerNum] = nil
        return
    end

    if not getPlayerSquare(playerObj) then
        state.lastBusyTick = TickCounter
        debugLog("wait", "player=" .. tostring(playerNum), "reason=nil-square")
        return
    end

    if isTimedActionQueueBusy(playerObj) then
        state.lastBusyTick = TickCounter
        debugLog("wait", "player=" .. tostring(playerNum), "reason=action-queue-busy", "pending=" .. tostring(queueSize(state)))
        return
    end

    if TickCounter - (state.lastBusyTick or 0) < MP_POST_ACTION_CLEAR_DELAY_TICKS then return end
    if TickCounter < (state.nextPassTick or 0) then return end

    pruneOrderList(state)
    if #state.itemOrder == 0 then
        PendingByPlayer[playerNum] = nil
        return
    end

    local processedThisPass = 0
    local placedThisPass = 0
    local transferredToMainThisPass = 0
    local gridCache = {}

    local i = 1
    while i <= #state.itemOrder and processedThisPass < MP_OVERFLOW_ITEMS_PER_PASS do
        local entry = state.itemOrder[i]

        if not entry or entry.removed or state.items[entry.item] ~= entry then
            table.remove(state.itemOrder, i)
        elseif TickCounter < (entry.nextTryTick or 0) then
            i = i + 1
        else
            local item = entry.item
            local result = tryAutoPositionCurrentContainer(playerObj, playerNum, item, gridCache)
            processedThisPass = processedThisPass + 1

            if result == "positioned" then
                placedThisPass = placedThisPass + 1
            end

            if not isDoneResult(result)
                and MP_ENABLE_MAIN_INVENTORY_FALLBACK
                and transferredToMainThisPass < MP_MAIN_INVENTORY_TRANSFERS_PER_PASS then
                local mainResult = tryQueueMainInventoryTransfer(playerObj, playerNum, item, gridCache)
                if mainResult == "queued-main-inventory-transfer" then
                    transferredToMainThisPass = transferredToMainThisPass + 1
                end
                result = mainResult
            end

            if isDoneResult(result) then
                debugLog("done", "player=" .. tostring(playerNum), "result=" .. tostring(result), "item=" .. getItemName(item), "id=" .. getItemId(item))
                removeEntry(state, entry)
                table.remove(state.itemOrder, i)
            else
                rescheduleEntry(entry, result)
                debugLog("retry-later", "player=" .. tostring(playerNum), "result=" .. tostring(result), "attempts=" .. tostring(entry.attempts), "item=" .. getItemName(item), "id=" .. getItemId(item))
                i = i + 1
            end
        end
    end

    state.nextPassTick = TickCounter + MP_OVERFLOW_PASS_DELAY_TICKS

    if DEBUG_MP_AUTODROP and processedThisPass > 0 then
        debugLog("pass", "player=" .. tostring(playerNum), "processed=" .. tostring(processedThisPass), "placed=" .. tostring(placedThisPass), "toMain=" .. tostring(transferredToMainThisPass), "remaining=" .. tostring(queueSize(state)))
    end

    pruneOrderList(state)
    if #state.itemOrder == 0 or queueSize(state) == 0 then
        PendingByPlayer[playerNum] = nil
    end
end

local function mpSafeProcessItems(playerNum, items)
    local playerObj = getSpecificPlayer(playerNum)
    if not playerObj or playerObj:isDead() then return end

    for _, item in ipairs(items or {}) do
        if item and not isEquippedWornOrAttached(playerObj, item) then
            enqueueItem(playerNum, item, "process-items-call")
        end
    end
end

local function mpSafeProcessQueues()
    TickCounter = TickCounter + 1
    collectUnpositionedSets()
    collectLegacyDropQueues()

    for playerNum, state in pairs(PendingByPlayer) do
        processPlayerQueue(playerNum, state)
    end
end

if originalProcessQueues then
    Events.OnTick.Remove(originalProcessQueues)
end

GridAutoDropSystem._processItems = mpSafeProcessItems
GridAutoDropSystem._processQueues = mpSafeProcessQueues
GridAutoDropSystem._dropQueues = {}

Events.OnTick.Add(GridAutoDropSystem._processQueues)

print(
    PATCH_TAG
    .. " installed=true"
    .. " mode=mp-throttled-main-inventory-recovery"
    .. " itemsPerPass=" .. tostring(MP_OVERFLOW_ITEMS_PER_PASS)
    .. " mainTransfersPerPass=" .. tostring(MP_MAIN_INVENTORY_TRANSFERS_PER_PASS)
    .. " passDelayTicks=" .. tostring(MP_OVERFLOW_PASS_DELAY_TICKS)
    .. " postActionClearDelayTicks=" .. tostring(MP_POST_ACTION_CLEAR_DELAY_TICKS)
)
