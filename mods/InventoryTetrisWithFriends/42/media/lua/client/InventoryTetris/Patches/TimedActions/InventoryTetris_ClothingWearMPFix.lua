-- Inventory Tetris: Wear / Clothing-Extra MP Fix (client)
--
-- Purpose:
-- Vanilla wear timed actions (ISWearClothing, ISClothingExtraAction,
-- ISUnequipAction) trust the client in MP but resolve the item they act on
-- ONLY through the player's main inventory container (getItemById). Inventory
-- Tetris makes players store watches/knee pads/etc. in equipped bags, so:
--   - If the transfer queued by transferIfNeeded is cancelled or the server
--     hasn't applied it yet, the action's item lookup returns nil and the
--     vanilla start() nil-indexes -> the wear silently fails ("can't use knee
--     pads in multiplayer", "watch won't go on the wrist").
--   - ISClothingExtraAction:complete() destroys the old item and creates a
--     brand-new instance (new item ID) for the left/right variant. The main
--     inventory grid data still references the old ID, leaving a stale stack
--     entry and a desynced grid between client and server.
--
-- Fixes (client-side only; the server keeps its strict vanilla validation):
--   1. Resolve the action's item across the whole player inventory (main inv +
--      every equipped container) by ID, matching vanilla's MP intent.
--   2. If the item is not yet in the main inventory, chain a transfer first and
--      re-queue the same action when it completes (same pattern as
--      InventoryTetris_HotbarAttachTransferFix).
--   3. After ISClothingExtraAction:complete(), eagerly drop the stale grid
--      stack entry of the swapped-away item so the grid never shows a dead
--      stack and the synced ModData stays consistent.
--
-- DEBUG_WEAR_MP adds console tracing of the whole wear/swap chain plus a
-- worn-item revert watcher. Default OFF.

local PATCH_TAG = "[INVENTORY_TETRISP][WearMPFix]"
local DEBUG_WEAR_MP = false
local DEBUG_UNEQUIP = false

local function debugLog(...)
    if not DEBUG_WEAR_MP then
        return
    end

    local msg = PATCH_TAG
    for i = 1, select("#", ...) do
        msg = msg .. " " .. tostring(select(i, ...))
    end
    print(msg)
end

local function unequipLog(...)
    if not DEBUG_UNEQUIP then
        return
    end

    local msg = PATCH_TAG .. " UNEQUIP"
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
    if not item then
        return "nil"
    end

    if item.getFullType then
        return safeCall(tostring(item), function() return tostring(item:getFullType()) end)
    end

    return tostring(item)
end

local function getItemId(item)
    if not item then
        return nil
    end

    if item.getID then
        return safeCall(nil, function() return item:getID() end)
    end

    return nil
end

local function getContainerName(container)
    if not container then
        return "nil"
    end

    local containingItem = safeCall(nil, function() return container:getContainingItem() end)
    if containingItem then
        return tostring(containingItem:getFullType()) .. " / " .. tostring(containingItem:getName())
    end

    return safeCall("?", function() return tostring(container:getType()) end)
end

local function getPlayerNum(character)
    if not character or not character.getPlayerNum then
        return 0
    end

    return safeCall(0, function() return character:getPlayerNum() end)
end

-- Finds an item anywhere on the player: main inventory first (matches vanilla),
-- then every equipped container. Item references can go stale in MP when the
-- server re-syncs an item under the same ID, so this re-resolves by ID.
-- Pass an explicit itemId to look up without a live item reference.
local function resolveItemById(character, item, itemId)
    if not character then
        return nil
    end

    itemId = itemId or (item and getItemId(item))
    if not itemId then
        return nil
    end

    local playerObj = getSpecificPlayer(getPlayerNum(character))
    if not playerObj then
        return nil
    end

    local mainInv = playerObj:getInventory()
    local direct = safeCall(nil, function() return mainInv:getItemById(itemId) end)
    if direct then
        return direct
    end

    local found = nil
    local okUtil, ItemUtil = pcall(require, "Notloc/ItemUtil")
    if okUtil and type(ItemUtil) == "table" and ItemUtil.forEachItemOnPlayer then
        ItemUtil.forEachItemOnPlayer(playerObj, function(candidate, _)
            if not found and candidate and getItemId(candidate) == itemId then
                found = candidate
            end
        end)
    end

    if not found then
        found = safeCall(nil, function() return mainInv:getItemByIdRecurse(itemId) end)
    end

    return found
end

-- Queues a transfer that re-queues the same wear action once the item reaches
-- the destination container. Mirrors InventoryTetris_HotbarAttachTransferFix.
local function queueWearAfterTransfer(action, character, item, srcContainer, destContainer, retryFactory)
    local okUtil, TransferUtil = pcall(require, "TimedActions/ISInventoryTransferUtil")
    if not okUtil or not TransferUtil or not TransferUtil.newInventoryTransferAction then
        warnLog("transfer util unavailable; aborting wear", getItemName(item))
        action:forceStop()
        return
    end

    local transfer = TransferUtil.newInventoryTransferAction(character, item, srcContainer, destContainer)
    if not transfer or transfer.ignoreAction then
        warnLog("could not create transfer for wear", getItemName(item), getContainerName(srcContainer))
        action:forceStop()
        return
    end

    -- The staging hop goes into the main inventory even when the pocket grid is
    -- full; the wear action consumes the item right after, so the fit check in
    -- ISInventoryTransferAction.isValid must not refuse it (tetrisBypassFitCheck
    -- is only set by this staging code, never by user-facing transfers).
    transfer.tetrisBypassFitCheck = true

    local itemId = getItemId(item)
    debugLog("chaining transfer before wear", getItemName(item), "from", getContainerName(srcContainer))

    transfer:setOnComplete(function()
        local resolved = resolveItemById(character, nil, itemId)

        if resolved and resolved:getContainer() == destContainer then
            debugLog("transfer done; re-queueing wear", getItemName(resolved))
            local retry = retryFactory(character, resolved)
            if retry then
                ISTimedActionQueue.add(retry)
            end
        else
            debugLog("transfer done but item unavailable; skipping wear", getItemName(item))
        end
    end)

    action:forceStop()
    ISTimedActionQueue.add(transfer)
end

-- ---------------------------------------------------------------------------
-- ISWearClothing
-- ---------------------------------------------------------------------------

local function installWearClothingPatch()
    if not ISWearClothing then
        return
    end

    if ISWearClothing.__InventoryTetrisWearMPFixInstalled then
        return
    end
    ISWearClothing.__InventoryTetrisWearMPFixInstalled = true

    local og_start = ISWearClothing.start

    function ISWearClothing:start()
        if isClient() then
            local resolved = resolveItemById(self.character, self.item)
            if resolved then
                self.item = resolved
            end

            if not self.item then
                debugLog("ISWearClothing:start item not found; stopping cleanly")
                self:forceStop()
                return
            end

            local container = safeCall(nil, function() return self.item:getContainer() end)
            local mainInv = safeCall(nil, function() return self.character:getInventory() end)
            if container and mainInv and container ~= mainInv then
                debugLog("ISWearClothing:start item outside main inventory", getItemName(self.item), getContainerName(container))
                queueWearAfterTransfer(self, self.character, self.item, container, mainInv, function(character, item)
                    return ISWearClothing:new(character, item, 50)
                end)
                return
            end
        end

        og_start(self)
    end
end

-- ---------------------------------------------------------------------------
-- ISClothingExtraAction
-- ---------------------------------------------------------------------------

local function installClothingExtraPatch()
    if not ISClothingExtraAction then
        return
    end

    if ISClothingExtraAction.__InventoryTetrisWearMPFixInstalled then
        return
    end
    ISClothingExtraAction.__InventoryTetrisWearMPFixInstalled = true

    local og_start = ISClothingExtraAction.start
    local og_complete = ISClothingExtraAction.complete

    function ISClothingExtraAction:start()
        if isClient() then
            local resolved = resolveItemById(self.character, self.item)
            if resolved then
                self.item = resolved
            end

            if not self.item then
                debugLog("ISClothingExtraAction:start item not found; stopping cleanly")
                self:forceStop()
                return
            end

            -- Remember where the old item sits in the grid so complete() can
            -- clean the stale entry up. Only tracked while the item is in the
            -- main inventory grid; bag grids are keyed per container and the
            -- refresh logic removes dead IDs there.
            self._tetrisOldStack = nil
            self._tetrisOldGrid = nil
            self._tetrisOldItemId = getItemId(self.item)

            local container = safeCall(nil, function() return self.item:getContainer() end)
            local mainInv = safeCall(nil, function() return self.character:getInventory() end)
            if container and mainInv and container == mainInv then
                local okGrid, ItemContainerGrid = pcall(require, "InventoryTetris/Model/ItemContainerGrid")
                if okGrid and type(ItemContainerGrid) == "table" and ItemContainerGrid.GetOrCreate then
                    local containerGrid = safeCall(nil, function()
                        return ItemContainerGrid.GetOrCreate(mainInv, getPlayerNum(self.character))
                    end)
                    if containerGrid then
                        self._tetrisOldStack, self._tetrisOldGrid = containerGrid:findStackByItem(self.item)
                    end
                end
            elseif container and mainInv and container ~= mainInv then
                debugLog("ISClothingExtraAction:start item outside main inventory", getItemName(self.item), getContainerName(container))
                queueWearAfterTransfer(self, self.character, self.item, container, mainInv, function(character, item)
                    return ISClothingExtraAction:new(character, item, self.extra)
                end)
                return
            end
        end

        og_start(self)
    end

    function ISClothingExtraAction:complete()
        local result = og_complete(self)

        if isClient() then
            self:tetrisCleanUpSwappedGridEntry()
        end

        return result
    end

    -- The vanilla swap removes the old item and adds a brand-new instance
    -- (new ID). Remove the old item's stack entry from the grid data so no
    -- stale ID survives in the synced player/container ModData.
    function ISClothingExtraAction:tetrisCleanUpSwappedGridEntry()
        local oldStack = self._tetrisOldStack
        local oldGrid = self._tetrisOldGrid
        local oldItemId = self._tetrisOldItemId

        if not oldStack or not oldGrid then
            return
        end

        if oldItemId and oldStack.itemIDs[oldItemId] then
            oldStack.itemIDs[oldItemId] = nil
            oldStack.count = math.max(0, (oldStack.count or 1) - 1)

            if oldStack._frontItem and getItemId(oldStack._frontItem) == oldItemId then
                oldStack._frontItem = nil
                oldStack._frontItemId = nil
            end
        end

        if oldStack.count <= 0 then
            debugLog("removing stale grid entry after clothing swap", getItemName(self.item), "extra", tostring(self.extra))
            oldGrid:_removeStack(oldStack)
        end
    end
end

-- ---------------------------------------------------------------------------
-- ISUnequipAction
-- ---------------------------------------------------------------------------

local function installUnequipPatch()
    if not ISUnequipAction then
        return
    end

    if ISUnequipAction.__InventoryTetrisWearMPFixInstalled then
        return
    end
    ISUnequipAction.__InventoryTetrisWearMPFixInstalled = true

    local og_start = ISUnequipAction.start
    local og_complete = ISUnequipAction.complete

    function ISUnequipAction:start()
        if isClient() then
            local resolved = resolveItemById(self.character, self.item)
            if resolved then
                self.item = resolved
            end

            if not self.item then
                debugLog("ISUnequipAction:start item not found; stopping cleanly")
                self:forceStop()
                return
            end
        end

        og_start(self)
    end

    -- DEBUG_UNEQUIP: reports where the unequipped item actually ended up, so a
    -- "my bag vanished" report can be traced to the exact container/state.
    function ISUnequipAction:complete()
        local result = og_complete(self)

        if DEBUG_UNEQUIP and isClient() then
            local item = self.item
            local container = safeCall(nil, function() return item:getContainer() end)
            local worn = safeCall(false, function() return self.character:getWornItems():contains(item) end)
            local mainInv = safeCall(nil, function() return self.character:getInventory() end)
            local inMain = container ~= nil and mainInv ~= nil and container == mainInv

            local hasGridStack = nil
            if inMain then
                local okGrid, ItemContainerGrid = pcall(require, "InventoryTetris/Model/ItemContainerGrid")
                if okGrid and ItemContainerGrid then
                    local grid = safeCall(nil, function()
                        return ItemContainerGrid.GetOrCreate(mainInv, getPlayerNum(self.character))
                    end)
                    if grid then
                        hasGridStack = grid:findStackByItem(item) ~= nil
                    end
                end
            end

            unequipLog(
                "complete", "item=" .. getItemName(item), "id=" .. tostring(getItemId(item)),
                "container=" .. getContainerName(container),
                "inMainInv=" .. tostring(inMain),
                "gridStack=" .. tostring(hasGridStack),
                "stillWorn=" .. tostring(worn),
                "reason=" .. tostring(safeCall(nil, function() return self.reason end))
            )
        end

        return result
    end
end

-- ---------------------------------------------------------------------------
-- Worn-item revert watcher (debug only)
-- ---------------------------------------------------------------------------

local RevertWatch = nil

local function installRevertWatcher()
    if not DEBUG_WEAR_MP then
        return
    end

    RevertWatch = {
        wornByPlayer = {},
        tick = 0,
    }

    Events.OnTick.Add(function()
        RevertWatch.tick = RevertWatch.tick + 1
        if RevertWatch.tick % 90 ~= 0 then
            return
        end

        for playerNum = 0, getNumActivePlayers() - 1 do
            local playerObj = getSpecificPlayer(playerNum)
            if playerObj then
                local nowWorn = {}
                local wornItems = safeCall(nil, function() return playerObj:getWornItems() end)
                if wornItems then
                    for i = 0, wornItems:size() - 1 do
                        local entry = safeCall(nil, function() return wornItems:get(i) end)
                        local item = entry and safeCall(nil, function() return entry:getItem() end)
                        local itemId = item and getItemId(item)
                        if itemId then
                            nowWorn[itemId] = true
                        end
                    end
                end

                for itemId, _ in pairs(RevertWatch.wornByPlayer[playerNum] or {}) do
                    if not nowWorn[itemId] then
                        debugLog("worn item no longer worn (possible revert)", "itemId=" .. tostring(itemId))
                    end
                end

                RevertWatch.wornByPlayer[playerNum] = nowWorn
            end
        end
    end)

    Events.OnClothingUpdated.Add(function(character)
        debugLog("OnClothingUpdated", "player=" .. tostring(getPlayerNum(character)))
    end)
end

-- ---------------------------------------------------------------------------
-- Installation
-- ---------------------------------------------------------------------------

Events.OnGameBoot.Add(function()
    pcall(require, "TimedActions/ISWearClothing")
    pcall(require, "TimedActions/ISClothingExtraAction")
    pcall(require, "TimedActions/ISUnequipAction")
    pcall(require, "TimedActions/ISInventoryTransferUtil")

    installWearClothingPatch()
    installClothingExtraPatch()
    installUnequipPatch()
    installRevertWatcher()

    debugLog("installed")
    print(PATCH_TAG .. " active")
end)
