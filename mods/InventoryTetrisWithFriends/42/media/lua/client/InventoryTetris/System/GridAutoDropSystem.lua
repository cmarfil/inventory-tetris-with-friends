local TetrisItemCategory = require("InventoryTetris/Data/TetrisItemCategory")
local ItemContainerGrid = require("InventoryTetris/Model/ItemContainerGrid")
local ItemUtil = require("Notloc/ItemUtil")

-- Corrects unpositioned items without fighting equipment, hotbar, or timed actions.
local GridAutoDropSystem = {}

GridAutoDropSystem._dropQueues = {}
GridAutoDropSystem.DEBUG = false

-- Public-safe defaults: do not restore the old aggressive behavior.
GridAutoDropSystem.ALLOW_CROSS_CONTAINER_RESCUE = false
GridAutoDropSystem.ALLOW_KEYRING_RESCUE = true
GridAutoDropSystem.ALLOW_DROP_TO_FLOOR = false
GridAutoDropSystem.ALLOW_FORCE_POSITION_OR_EQUIP = false

-- Narrow repair path for world/action-created overflow in main inventory only.
-- This does not re-enable broad cross-container rescue.
GridAutoDropSystem.ALLOW_MAIN_INVENTORY_TO_EQUIPPED_CONTAINER_RESCUE = true
GridAutoDropSystem.PATCH_VERSION = "MainInventoryVisibleYOrderRescue_v4"

local function debugLog(...)
    if not GridAutoDropSystem.DEBUG then
        return
    end

    local msg = "[INVENTORY_TETRISP] DEBUG GridAutoDropSystem:"
    for i = 1, select("#", ...) do
        msg = msg .. " " .. tostring(select(i, ...))
    end
    print(msg)
end

local function warnLog(...)
    local msg = "[INVENTORY_TETRISP] WARNING GridAutoDropSystem:"
    for i = 1, select("#", ...) do
        msg = msg .. " " .. tostring(select(i, ...))
    end
    print(msg)
end

local function getItemName(item)
    if not item then
        return "nil"
    end

    if item.getFullType then
        return tostring(item:getFullType())
    end

    return tostring(item)
end

local function isTimedActionQueueBusy(playerObj)
    if not playerObj then
        return true
    end

    local queueObj = ISTimedActionQueue.getTimedActionQueue(playerObj)
    if not queueObj then
        return true
    end

    return queueObj.current ~= nil or #queueObj.queue > 0
end

local function isHotbarAttached(playerObj, item)
    if not playerObj or not item then
        return false
    end

    if item.getAttachedSlot then
        local ok, slot = pcall(function()
            return item:getAttachedSlot()
        end)
        if ok and slot and slot > -1 then
            return true
        end
    end

    if item.getAttachedToModel then
        local ok, model = pcall(function()
            return item:getAttachedToModel()
        end)
        if ok and model then
            return true
        end
    end

    if playerObj.isAttachedItem then
        local ok, attached = pcall(function()
            return playerObj:isAttachedItem(item)
        end)
        if ok and attached then
            return true
        end
    end

    local hotbar = getPlayerHotbar and getPlayerHotbar(playerObj:getPlayerNum()) or nil
    if hotbar and hotbar.isInHotbar then
        local ok, inHotbar = pcall(function()
            return hotbar:isInHotbar(item)
        end)
        if ok and inHotbar then
            return true
        end
    end

    return false
end

local function isEquippedWornOrAttached(playerObj, item)
    if not playerObj or not item then
        return false
    end

    if item:isEquipped() then
        return true
    end

    if isHotbarAttached(playerObj, item) then
        return true
    end

    local wornItems = playerObj:getWornItems()
    if wornItems then
        for i = 0, wornItems:size() - 1 do
            local wornItem = wornItems:get(i):getItem()
            if wornItem == item then
                return true
            end
        end
    end

    return false
end

local function safeQueueAction(action, reason, item)
    if not action then
        return false
    end

    if action.isValid then
        local okValid, validOrErr = pcall(function()
            return action:isValid()
        end)

        if not okValid then
            warnLog("corrective action validation errored; skipped", tostring(reason), getItemName(item), tostring(validOrErr))
            return false
        end

        if validOrErr ~= true then
            debugLog("corrective action invalid; skipped", tostring(reason), getItemName(item))
            return false
        end
    end

    local ok, err = pcall(function()
        ISTimedActionQueue.add(action)
    end)

    if not ok then
        warnLog("failed to queue corrective action", tostring(reason), getItemName(item), tostring(err))
        return false
    end

    return true
end

local function tryPositionInCurrentContainer(playerNum, item, isDisorganized, gridCache)
    local currentContainer = item and item:getContainer()
    if not currentContainer then
        return false
    end

    local containerGrid = gridCache[currentContainer] or ItemContainerGrid.GetOrCreate(currentContainer, playerNum)
    gridCache[currentContainer] = containerGrid

    if containerGrid:canAddItem(item) and containerGrid:autoPositionItem(item, isDisorganized) then
        return true
    end

    return false
end

local function addContainerIfValid(containerList, seenContainers, container, mainInv)
    if container and container ~= mainInv and not seenContainers[container] then
        seenContainers[container] = true
        table.insert(containerList, container)
    end
end

local function getButtonY(button, fallback)
    if button and button.getY then
        local ok, value = pcall(function()
            return button:getY()
        end)
        if ok and value ~= nil then
            return value
        end
    end

    return fallback or 0
end

local function getButtonX(button, fallback)
    if button and button.getX then
        local ok, value = pcall(function()
            return button:getX()
        end)
        if ok and value ~= nil then
            return value
        end
    end

    return fallback or 0
end

local function getVisibleEquippedContainerOrder(playerObj, playerNum, mainInv)
    local orderedContainers = {}
    local seenContainers = {}

    local inventoryPage = getPlayerInventory and getPlayerInventory(playerNum) or nil
    local buttonRows = {}

    if inventoryPage and inventoryPage.backpacks then
        for index, button in ipairs(inventoryPage.backpacks) do
            if button and button.inventory then
                table.insert(buttonRows, {
                    button = button,
                    inventory = button.inventory,
                    index = index,
                    y = getButtonY(button, index),
                    x = getButtonX(button, 0),
                })
            end
        end
    end

    table.sort(buttonRows, function(a, b)
        if a.y ~= b.y then
            return a.y < b.y
        end

        if a.x ~= b.x then
            return a.x < b.x
        end

        return a.index < b.index
    end)

    for _, row in ipairs(buttonRows) do
        addContainerIfValid(orderedContainers, seenContainers, row.inventory, mainInv)
    end

    -- Fallback for equipped containers that exist but are not currently represented
    -- by visible backpack buttons. These are appended after visible top-to-bottom order.
    local fallbackContainers = ItemUtil.getAllEquippedContainers(playerObj, true)
    if fallbackContainers then
        for _, container in ipairs(fallbackContainers) do
            addContainerIfValid(orderedContainers, seenContainers, container, mainInv)
        end
    end

    return orderedContainers
end

local function tryMainInventoryOverflowRescue(playerObj, playerNum, item, currentContainer)
    if not GridAutoDropSystem.ALLOW_MAIN_INVENTORY_TO_EQUIPPED_CONTAINER_RESCUE then
        return false
    end

    if not playerObj or not item or not currentContainer then
        return false
    end

    local mainInv = playerObj:getInventory()
    if currentContainer ~= mainInv then
        return false
    end

    local orderedContainers = getVisibleEquippedContainerOrder(playerObj, playerNum, mainInv)
    for _, container in ipairs(orderedContainers) do
        local equippedContainerGrid = ItemContainerGrid.GetOrCreate(container, playerNum)
        if equippedContainerGrid and equippedContainerGrid:canAddItem(item) then
            local transfer = ISInventoryTransferAction:new(playerObj, item, currentContainer, container, 1)
            transfer.enforceTetrisRules = true
            transfer.preventMerge = true

            if safeQueueAction(transfer, "main-inventory-overflow-to-visible-equipped-container", item) then
                return true
            end
        end
    end

    return false
end

local function tryCrossContainerRescue(playerObj, playerNum, item, currentContainer, containers)
    if not GridAutoDropSystem.ALLOW_CROSS_CONTAINER_RESCUE then
        return false
    end

    for _, container in ipairs(containers) do
        local equippedContainerGrid = ItemContainerGrid.GetOrCreate(container, playerNum)
        if currentContainer ~= container and equippedContainerGrid:canAddItem(item) then
            local transfer = ISInventoryTransferAction:new(playerObj, item, currentContainer, container, 1)
            transfer.enforceTetrisRules = true
            if safeQueueAction(transfer, "move-to-equipped-container", item) then
                return true
            end
        end
    end

    return false
end

local function tryKeyringRescue(playerObj, playerNum, item, currentContainer, mainInv)
    if not GridAutoDropSystem.ALLOW_KEYRING_RESCUE then
        return false
    end

    if not item or not currentContainer or not mainInv then
        return false
    end

    if TetrisItemCategory.getCategory(item) ~= TetrisItemCategory.KEY then
        return false
    end

    local keyRings = mainInv:getAllTag(ItemTag.KEY_RING, ArrayList.new())
    for i = 0, keyRings:size() - 1 do
        local keyRing = keyRings:get(i)
        local container = keyRing and keyRing:getItemContainer() or nil

        if container and container ~= currentContainer then
            local keyRingGrid = ItemContainerGrid.GetOrCreate(container, playerNum)
            if keyRingGrid and keyRingGrid:canAddItem(item) then
                local transfer = ISInventoryTransferAction:new(playerObj, item, currentContainer, container, 1)
                transfer.enforceTetrisRules = true
                transfer.preventMerge = true

                if safeQueueAction(transfer, "move-key-to-keyring", item) then
                    return true
                end
            end
        end
    end

    return false
end

function GridAutoDropSystem._processItems(playerNum, items)
    local playerObj = getSpecificPlayer(playerNum)
    if not playerObj or playerObj:isDead() then return end

    if isTimedActionQueueBusy(playerObj) then
        debugLog("deferring _processItems; action queue busy")
        GridAutoDropSystem._dropQueues[playerNum] = GridAutoDropSystem._dropQueues[playerNum] or {}
        for _, item in ipairs(items) do
            if item and not isEquippedWornOrAttached(playerObj, item) then
                GridAutoDropSystem._dropQueues[playerNum][item] = true
            end
        end
        return
    end

    local isDisorganized = playerObj:hasTrait(CharacterTrait.DISORGANIZED)
    local containers = ItemUtil.getAllEquippedContainers(playerObj)
    local mainInv = playerObj:getInventory()
    local gridCache = {}

    for _, item in ipairs(items) do
        if item and isEquippedWornOrAttached(playerObj, item) then
            debugLog("skipping equipped/worn/attached item", getItemName(item))
        elseif item then
            local currentContainer = item:getContainer()
            local placed = false

            if currentContainer then
                -- Keys are intentionally handled first, so picked-up loose keys can go
                -- directly into the keyring instead of being placed into the main grid.
                placed = tryKeyringRescue(playerObj, playerNum, item, currentContainer, mainInv)

                if not placed then
                    placed = tryPositionInCurrentContainer(playerNum, item, isDisorganized, gridCache)
                end

                if not placed then
                    placed = tryMainInventoryOverflowRescue(playerObj, playerNum, item, currentContainer)
                end

                if not placed then
                    placed = tryCrossContainerRescue(playerObj, playerNum, item, currentContainer, containers)
                end

                if not placed then
                    GridAutoDropSystem._handleDropItem(item, playerNum)
                end
            end
        end
    end
end

function GridAutoDropSystem._handleDropItem(item, playerNum)
    if not item then
        return false
    end

    local playerObj = getSpecificPlayer(playerNum)
    if not playerObj or playerObj:isDead() or isEquippedWornOrAttached(playerObj, item) then
        return false
    end

    if GridAutoDropSystem._isItemUndroppable(item) then
        return GridAutoDropSystem._forceItemIntoInventoryOrHands(item, playerNum)
    end

    if not GridAutoDropSystem.ALLOW_DROP_TO_FLOOR then
        debugLog("leaving unpositioned item in overflow/current container", getItemName(item))
        return false
    end

    item:setFavorite(false)
    local transfer = ISInventoryTransferAction:new(playerObj, item, item:getContainer(), ISInventoryPage.GetFloorContainer(playerNum), 1)
    return safeQueueAction(transfer, "drop-to-floor", item)
end

function GridAutoDropSystem._isItemUndroppable(item)
    return instanceof(item, "Moveable") and item:getSpriteGrid() == nil and not item:CanBeDroppedOnFloor()
end

function GridAutoDropSystem._forceItemIntoInventoryOrHands(item, playerNum)
    if not GridAutoDropSystem.ALLOW_FORCE_POSITION_OR_EQUIP then
        debugLog("force-position/equip disabled", getItemName(item))
        return false
    end

    local playerObj = getSpecificPlayer(playerNum)
    if not playerObj or playerObj:isDead() then return false end
    if isEquippedWornOrAttached(playerObj, item) then return false end
    if GridAutoDropSystem._attemptToForcePositionItem(item, playerObj, playerNum) then return true end
    if GridAutoDropSystem._attemptToForceEquipItem(item, playerObj, playerNum) then return true end
    return false
end

function GridAutoDropSystem._attemptToForcePositionItem(item, playerObj, playerNum)
    if not item or isEquippedWornOrAttached(playerObj, item) then
        return false
    end

    local inventory = playerObj:getInventory()
    local grid = ItemContainerGrid.GetOrCreate(inventory, playerNum)
    if grid:canAddItem(item) then
        local transfer = ISInventoryTransferAction:new(playerObj, item, item:getContainer(), inventory, 1)
        return safeQueueAction(transfer, "force-position-main-inventory", item)
    end

    local wornItems = playerObj:getWornItems()
    for i = 0, wornItems:size() - 1 do
        local wornItem = wornItems:get(i):getItem()
        if wornItem:IsInventoryContainer() then
            local grid = ItemContainerGrid.GetOrCreate(wornItem:getInventory(), playerNum)
            if grid:canAddItem(item) then
                local transfer = ISInventoryTransferAction:new(playerObj, item, item:getContainer(), wornItem:getInventory(), 1)
                return safeQueueAction(transfer, "force-position-worn-container", item)
            end
        end
    end

    return false
end

function GridAutoDropSystem._attemptToForceEquipItem(item, playerObj, playerNum)
    if not item or isEquippedWornOrAttached(playerObj, item) then
        return false
    end

    local primHand = playerObj:getPrimaryHandItem()
    local secHand = playerObj:getSecondaryHandItem()
    local requiresBothHands = item:isRequiresEquippedBothHands()

    if not instanceof(primHand, "Moveable") then
        return safeQueueAction(ISEquipWeaponAction:new(playerObj, item, 0, true, requiresBothHands), "force-equip-primary", item)
    end

    if not requiresBothHands and not instanceof(secHand, "Moveable") then
        return safeQueueAction(ISEquipWeaponAction:new(playerObj, item, 0, false, requiresBothHands), "force-equip-secondary", item)
    end

    return false
end

local function isItemInEquipOrWearQueue(playerObj, item)
    if not playerObj or type(ISTimedActionQueue) ~= "table" or not ISTimedActionQueue.getTimedActionQueue then
        return false
    end
    local queue = ISTimedActionQueue.getTimedActionQueue(playerObj)
    if not queue or not queue.queue then
        return false
    end
    for i = 1, #queue.queue do
        local action = queue.queue[i]
        local isWearOrEquip = (action.Type == "ISWearClothing" or action.Type == "ISEquipWeaponAction")
        if isWearOrEquip and action.item == item then
            return true
        end
    end
    return false
end

function GridAutoDropSystem._processQueues()
    for playerNum, itemSet in pairs(ItemContainerGrid._unpositionedItemSetsByPlayer) do
        local playerObj = getSpecificPlayer(playerNum)
        GridAutoDropSystem._dropQueues[playerNum] = GridAutoDropSystem._dropQueues[playerNum] or {}

        for item, _ in pairs(itemSet) do
            if item and (not playerObj or not isEquippedWornOrAttached(playerObj, item)) then
                if not isItemInEquipOrWearQueue(playerObj, item) then
                    GridAutoDropSystem._dropQueues[playerNum][item] = true
                end
            end
        end

        ItemContainerGrid._unpositionedItemSetsByPlayer[playerNum] = {}

        if playerObj and isTimedActionQueueBusy(playerObj) then
            debugLog("queued unpositioned items for later; action queue busy")
        end
    end

    for playerNum, itemMap in pairs(GridAutoDropSystem._dropQueues) do
        local playerObj = getSpecificPlayer(playerNum)
        if playerObj and not isTimedActionQueueBusy(playerObj) then
            local itemsToDrop = {}
            for item, _ in pairs(itemMap) do
                if item and not isEquippedWornOrAttached(playerObj, item) then
                    if not isItemInEquipOrWearQueue(playerObj, item) then
                        table.insert(itemsToDrop, item)
                    end
                end
            end

            GridAutoDropSystem._dropQueues[playerNum] = nil
            GridAutoDropSystem._processItems(playerNum, itemsToDrop)
        end
    end
end

Events.OnTick.Add(GridAutoDropSystem._processQueues)

return GridAutoDropSystem