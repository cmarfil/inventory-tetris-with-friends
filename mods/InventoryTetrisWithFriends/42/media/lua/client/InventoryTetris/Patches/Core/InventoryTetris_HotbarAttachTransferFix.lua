require "Hotbar/ISHotbar"
require "TimedActions/ISInventoryTransferAction"
require "TimedActions/ISInventoryTransferUtil"
require "TimedActions/ISAttachItemHotbar"
require "TimedActions/ISDetachItemHotbar"

local ENABLE_HOTBAR_ATTACH_TRANSFER_FIX = true
local DEBUG_HOTBAR_ATTACH_TRANSFER_FIX = false

local function debugLog(...)
    if not DEBUG_HOTBAR_ATTACH_TRANSFER_FIX then
        return
    end

    local msg = "[INVENTORY_TETRISP] HotbarAttachTransferFix:"
    for i = 1, select("#", ...) do
        msg = msg .. " " .. tostring(select(i, ...))
    end
    print(msg)
end

local function getHotbarCharacter(hotbar)
    return hotbar and (hotbar.chr or hotbar.character) or nil
end

local function getItemName(item)
    if item and item.getFullType then
        return tostring(item:getFullType())
    end
    return tostring(item)
end

local function getContainerName(container)
    if not container then
        return "nil"
    end

    local containingItem = container:getContainingItem()
    if containingItem then
        return tostring(containingItem:getFullType()) .. " / " .. tostring(containingItem:getName())
    end

    return tostring(container:getType())
end

local function getMainInventoryItem(character, item)
    if not character or not item then
        return nil
    end

    local inv = character:getInventory()
    if not inv then
        return nil
    end

    if item.getID and inv.containsID and inv:containsID(item:getID()) then
        if inv.getItemById then
            return inv:getItemById(item:getID()) or item
        end
        return item
    end

    if inv:contains(item) then
        return item
    end

    return nil
end

local function isItemInMainInventory(character, item)
    return getMainInventoryItem(character, item) ~= nil
end

local function isPlayerOwnedSource(character, container)
    if not character or not container then
        return false
    end

    local inv = character:getInventory()
    if container == inv then
        return true
    end

    if container.isInCharacterInventory and container:isInCharacterInventory(character) then
        return true
    end

    if container.getOutermostContainer then
        local ok, root = pcall(function()
            return container:getOutermostContainer()
        end)
        if ok and root == inv then
            return true
        end
    end

    return false
end

local function itemNeedsTransfer(character, item)
    if not character or not item then
        return false
    end

    if isItemInMainInventory(character, item) then
        return false
    end

    if luautils and luautils.haveToBeTransfered then
        local ok, result = pcall(function()
            return luautils.haveToBeTransfered(character, item)
        end)
        if ok then
            return result == true
        end
    end

    local container = item:getContainer()
    return container ~= nil and container ~= character:getInventory()
end

local function canUseSlot(hotbar, item, slotIndex)
    if not hotbar or not item or not slotIndex then
        return false
    end

    local slot = hotbar.availableSlot and hotbar.availableSlot[slotIndex]
    if not slot then
        return false
    end

    if not hotbar.canBeAttached then
        return true
    end

    local ok, result = pcall(function()
        return hotbar:canBeAttached(slot, item)
    end)

    if not ok then
        debugLog("canBeAttached errored; allowing vanilla path", getItemName(item), tostring(result))
        return true
    end

    return result == true
end

local function getPendingKey(item, slotIndex)
    local itemKey = item and item.getID and tostring(item:getID()) or tostring(item)
    return itemKey .. "|" .. tostring(slotIndex)
end

Events.OnGameBoot.Add(function()
    if not ENABLE_HOTBAR_ATTACH_TRANSFER_FIX then
        return
    end

    if not ISHotbar or not ISHotbar.attachItem then
        return
    end

    if ISHotbar.InventoryTetrisHotbarAttachTransferFixInstalled then
        return
    end

    local oldAttachItem = ISHotbar.attachItem

    local function runOriginalAttach(hotbar, item, slot, slotIndex, slotDef, doAnim)
        if not hotbar then
            return nil
        end

        hotbar._InventoryTetrisHotbarAttachTransferFixBypass = true
        local ok, result = pcall(function()
            return oldAttachItem(hotbar, item, slot, slotIndex, slotDef, doAnim)
        end)
        hotbar._InventoryTetrisHotbarAttachTransferFixBypass = false

        if not ok then
            print("[INVENTORY_TETRISP] HotbarAttachTransferFix ERROR: " .. tostring(result))
            return nil
        end

        return result
    end

    local function onTransferComplete(hotbar, item, slot, slotIndex, slotDef, pendingKey)
        if hotbar and hotbar._InventoryTetrisHotbarAttachPending then
            hotbar._InventoryTetrisHotbarAttachPending[pendingKey] = nil
        end

        local character = getHotbarCharacter(hotbar)
        if not character or not item or character:isDead() then
            return
        end

        local itemInInventory = getMainInventoryItem(character, item)
        if not itemInInventory then
            debugLog("transfer completed but item is not in main inventory", getItemName(item), "container=" .. getContainerName(item:getContainer()))
            return
        end

        if itemInInventory:getAttachedSlot() ~= -1 then
            debugLog("item already attached after transfer", getItemName(itemInInventory), "slot=" .. tostring(itemInInventory:getAttachedSlot()))
            return
        end

        if itemInInventory:isBroken() then
            debugLog("item broke before attach", getItemName(itemInInventory))
            return
        end

        if not canUseSlot(hotbar, itemInInventory, slotIndex) then
            debugLog("slot no longer accepts item after transfer", getItemName(itemInInventory), "slotIndex=" .. tostring(slotIndex))
            return
        end

        debugLog("transfer complete; queueing vanilla attach", getItemName(itemInInventory), "slotIndex=" .. tostring(slotIndex))
        return runOriginalAttach(hotbar, itemInInventory, slot, slotIndex, slotDef, true)
    end

    function ISHotbar:attachItem(item, slot, slotIndex, slotDef, doAnim)
        if self._InventoryTetrisHotbarAttachTransferFixBypass then
            return oldAttachItem(self, item, slot, slotIndex, slotDef, doAnim)
        end

        if not ENABLE_HOTBAR_ATTACH_TRANSFER_FIX or not doAnim then
            return oldAttachItem(self, item, slot, slotIndex, slotDef, doAnim)
        end

        if not item or not item.getContainer then
            return oldAttachItem(self, item, slot, slotIndex, slotDef, doAnim)
        end

        local character = getHotbarCharacter(self)
        if not character or character:isDead() then
            return oldAttachItem(self, item, slot, slotIndex, slotDef, doAnim)
        end

        local playerInv = character:getInventory()
        local sourceContainer = item:getContainer()
        if not playerInv or not sourceContainer or sourceContainer == playerInv then
            return oldAttachItem(self, item, slot, slotIndex, slotDef, doAnim)
        end

        if not isPlayerOwnedSource(character, sourceContainer) then
            return oldAttachItem(self, item, slot, slotIndex, slotDef, doAnim)
        end

        if item:getAttachedSlot() ~= -1 or item:isBroken() or not item:getAttachmentType() then
            return oldAttachItem(self, item, slot, slotIndex, slotDef, doAnim)
        end

        if item:isEquipped() or character:isPrimaryHandItem(item) or character:isSecondaryHandItem(item) then
            return oldAttachItem(self, item, slot, slotIndex, slotDef, doAnim)
        end

        if not itemNeedsTransfer(character, item) then
            return oldAttachItem(self, item, slot, slotIndex, slotDef, doAnim)
        end

        if not canUseSlot(self, item, slotIndex) then
            return oldAttachItem(self, item, slot, slotIndex, slotDef, doAnim)
        end

        self._InventoryTetrisHotbarAttachPending = self._InventoryTetrisHotbarAttachPending or {}
        local pendingKey = getPendingKey(item, slotIndex)
        if self._InventoryTetrisHotbarAttachPending[pendingKey] then
            debugLog("attach already waiting on transfer", getItemName(item), "slotIndex=" .. tostring(slotIndex))
            return nil
        end

        local transfer = ISInventoryTransferUtil.newInventoryTransferAction(character, item, sourceContainer, playerInv, nil)
        if not transfer or transfer.ignoreAction then
            return oldAttachItem(self, item, slot, slotIndex, slotDef, doAnim)
        end

        self._InventoryTetrisHotbarAttachPending[pendingKey] = true
        transfer:setOnComplete(onTransferComplete, self, item, slot, slotIndex, slotDef, pendingKey)
        ISTimedActionQueue.add(transfer)

        debugLog("deferred attach until transfer completes", getItemName(item), "from=" .. getContainerName(sourceContainer), "slotIndex=" .. tostring(slotIndex))
        return nil
    end

    ISHotbar.InventoryTetrisHotbarAttachTransferFixInstalled = true
    print("[INVENTORY_TETRISP] HotbarAttachTransferFix active")
end)
