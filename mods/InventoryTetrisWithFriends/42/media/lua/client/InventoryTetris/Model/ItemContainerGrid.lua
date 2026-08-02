local TetrisItemData = require("InventoryTetris/Data/TetrisItemData")
local TetrisContainerData = require("InventoryTetris/Data/TetrisContainerData")
local TetrisPocketData = require("InventoryTetris/Data/TetrisPocketData")
local TetrisItemCategory = require("InventoryTetris/Data/TetrisItemCategory")
local TetrisValidation = require("InventoryTetris/Data/TetrisValidation")
local ItemStack = require("InventoryTetris/Model/ItemStack")
local ItemGrid = require("InventoryTetris/Model/ItemGrid")
local SearchGridAction = require("InventoryTetris/TimedActions/SearchGridAction")

local GRID_REFRESH_DELAY = 600
local PHYSICS_DELAY = 600

---@class ItemContainerGrid
---@field inventory ItemContainer
---@field playerNum integer
---@field player IsoPlayer
---@field containerDefinition ContainerGridDefinition
---@field isPlayerInventory boolean
---@field isOnPlayer boolean
---@field isFloor boolean
---@field grids ItemGrid[]
---@field overflow ItemStack[]
---@field secondaryGrids table
---@field _onSecondaryGridsAdded table
---@field _onSecondaryGridsRemoved table
---@field disableSecondaryGrids boolean
local ItemContainerGrid = {}

ItemContainerGrid._tempGrid = {}
ItemContainerGrid._gridCache = {}
ItemContainerGrid._unpositionedItemSetsByPlayer = {}

function ItemContainerGrid.getUnpositionedItemSetByPlayerNum(playerNum)
    local set = ItemContainerGrid._unpositionedItemSetsByPlayer[playerNum]
    if not set then
        set = {}
        ItemContainerGrid._unpositionedItemSetsByPlayer[playerNum] = set
    end
    return set
end

local function isItemInPlayerInventory(item)
    if not item then return false end
    
    local ok, res = pcall(function()
        return item:isInPlayerInventory()
    end)
    if ok and res ~= nil then
        return res
    end

    local container = item:getContainer()
    while container do
        local parent = container:getParent()
        if parent then
            if instanceof(parent, "IsoPlayer") then
                return true
            end
            if instanceof(parent, "InventoryItem") then
                container = parent:getContainer()
            else
                break
            end
        else
            break
        end
    end
    return false
end

function ItemContainerGrid:new(inventory, playerNum, definitionOverride)
    local o = {}
    setmetatable(o, self)
    self.__index = self

    o.inventory = inventory
    o.playerNum = playerNum
    o.containerDefinition = definitionOverride or TetrisContainerData.getContainerDefinition(inventory)

    local player = getSpecificPlayer(playerNum)
    o.isPlayerInventory = player and inventory == player:getInventory() or false
    o.isOnPlayer = o.isPlayerInventory or isItemInPlayerInventory(inventory:getContainingItem())

    o.isFloor = o.containerDefinition.trueType == "floor"
    o.grids = o:createGrids(inventory)
    o.overflow = {}

    o.secondaryGrids = {}
    o._onSecondaryGridsAdded = {}
    o._onSecondaryGridsRemoved = {}

    o.disableSecondaryGrids = definitionOverride or not o.isPlayerInventory
    o.player = getSpecificPlayer(playerNum)

    if o.disableSecondaryGrids then
        o:refresh()
    end

    return o
end

local function searchInventoryPageForContainerGrid(invPage, targetInventory)
    if not invPage then return nil end
    if invPage.inventoryPane.gridContainerUis then
        for _, containerGridUi in pairs(invPage.inventoryPane.gridContainerUis) do
            if containerGridUi.inventory == targetInventory then
                return containerGridUi.containerGrid
            end
        end
    end
    if invPage.inventoryPane.tetrisWindowManager then
        local window = invPage.inventoryPane.tetrisWindowManager:findWindowByInventory(targetInventory)
        if window then
            return window.gridContainerUi.containerGrid
        end
    end
    return nil
end

function ItemContainerGrid.GetOrCreate(inventory, playerNum, containerDefOverride)
    if not containerDefOverride then
        local containerGrid = ItemContainerGrid.FindInstance(inventory, playerNum)
        if containerGrid then return containerGrid end
        for playerN, grid in pairs(ItemContainerGrid._tempGrid) do
            if grid.inventory == inventory then
                ItemContainerGrid._tempGrid[playerN] = nil
            end
        end
    end
    local containerGrid = ItemContainerGrid:new(inventory, playerNum, containerDefOverride)
    if not containerDefOverride then
        ItemContainerGrid._gridCache[playerNum] = ItemContainerGrid._gridCache[playerNum] or {}
        table.insert(ItemContainerGrid._gridCache[playerNum], containerGrid)
    end
    return containerGrid
end

function ItemContainerGrid.CreateTemp(inventory, playerNum)
    local containerGrid = ItemContainerGrid.FindInstance(inventory, playerNum)
    if containerGrid then return containerGrid end
    local existingTempGrid = ItemContainerGrid._tempGrid[playerNum]
    if existingTempGrid and existingTempGrid.inventory == inventory then
        return existingTempGrid
    end
    local tempGrid = ItemContainerGrid:new(inventory, playerNum)
    ItemContainerGrid._tempGrid[playerNum] = tempGrid
    return tempGrid
end

function ItemContainerGrid.FindInstance(inventory, playerNum)
    if ItemContainerGrid._gridCache[playerNum] then
        for _, grid in ipairs(ItemContainerGrid._gridCache[playerNum]) do
            if grid.inventory == inventory then return grid end
        end
    end
    local playerObj = getSpecificPlayer(playerNum)
    if playerObj and inventory == playerObj:getInventory() then
        return ItemContainerGrid._getPlayerMainGrid(playerObj, playerNum)
    end
    local invPage = getPlayerInventory(playerNum)
    local containerGrid = searchInventoryPageForContainerGrid(invPage, inventory)
    if containerGrid then return containerGrid end
    invPage = getPlayerLoot(playerNum)
    containerGrid = searchInventoryPageForContainerGrid(invPage, inventory)
    if containerGrid then return containerGrid end
    return nil
end

ItemContainerGrid._playerMainGrids = {}
function ItemContainerGrid._getPlayerMainGrid(playerObj, playerNum)
    local inventory = playerObj:getInventory()
    local containerGrid = ItemContainerGrid._playerMainGrids[playerNum]
    if containerGrid and containerGrid.inventory ~= inventory then
        containerGrid = nil
    end
    if not containerGrid then
        containerGrid = ItemContainerGrid:new(inventory, playerNum)
        ItemContainerGrid._playerMainGrids[playerNum] = containerGrid
    end
    return containerGrid
end

function ItemContainerGrid:createGrids(container)
    local grids = {}
    for index, gridDef in ipairs(self.containerDefinition.gridDefinitions) do
        local grid = ItemGrid:new(self, index, container, self.containerDefinition, gridDef, self.isPlayerInventory)
        grids[index] = grid
    end
    return grids
end

function ItemContainerGrid:createSecondaryGrids(target)
    local containerDef = TetrisPocketData.getPocketDefinition(target)
    local grids = {}
    if not containerDef then return grids end
    for index, gridDef in ipairs(containerDef.gridDefinitions) do
        local grid = ItemGrid:new(self, index, self.inventory, containerDef, gridDef, true, target)
        grids[index] = grid
    end
    return grids
end

function ItemContainerGrid:areAnyUnsearched()
    for _, grid in ipairs(self.grids) do
        if grid and grid:isUnsearched(self.playerNum) then return true end
    end
    return false
end

function ItemContainerGrid:searchAll()
    local player = getSpecificPlayer(self.playerNum)
    for _, grid in ipairs(self.grids) do
        if grid and grid:isUnsearched(self.playerNum) then
            ISTimedActionQueue.add(SearchGridAction:new(player, grid))
        end
    end
end

function ItemContainerGrid:getSpecificGrid(index, secondaryTarget)
    local grids = secondaryTarget and self.secondaryGrids[secondaryTarget] or self.grids
    return grids[index]
end

function ItemContainerGrid:doesItemFit(item, gridX, gridY, gridIndex, rotate, secondaryTarget)
    local grid = self:getSpecificGrid(gridIndex, secondaryTarget)
    if not grid then return false end
    return grid:doesItemFit(item, gridX, gridY, rotate)
end

function ItemContainerGrid:doesItemFitSpecificGrid(item, gridIndex, secondaryTarget)
    local grid = self:getSpecificGrid(gridIndex, secondaryTarget)
    if not grid then return false end
    local w,h = TetrisItemData.getItemSize(item, false)
    return grid:doesItemFitAnywhere(item, w, h)
end

function ItemContainerGrid:doesItemFitAnywhere(item, w, h, ignoreItems)
    local ignoreMap = {}
    for _, grid in ipairs(self.grids) do
        if grid then
            for _, itm in ipairs(ignoreItems) do
                local stack = grid:findStackByItem(itm)
                if stack then ignoreMap[stack] = true end
            end
        end
    end
    for _, grids in pairs(self.secondaryGrids) do
        for _, grid in ipairs(grids) do
            if grid then
                for _, itm in ipairs(ignoreItems) do
                    local stack = grid:findStackByItem(itm)
                    if stack then ignoreMap[stack] = true end
                end
            end
        end
    end
    for _, grid in ipairs(self.grids) do
        if grid and grid:doesItemFitAnywhere(item, w, h, ignoreMap) then return true end
        if w ~= h and grid and grid:doesItemFitAnywhere(item, h, w, ignoreMap) then return true end
    end
    for _, grids in pairs(self.secondaryGrids) do
        for _, grid in ipairs(grids) do
            if grid and grid:doesItemFitAnywhere(item, w, h, ignoreMap) then return true end
            if w ~= h and grid and grid:doesItemFitAnywhere(item, h, w, ignoreMap) then return true end
        end
    end
    return false
end

function ItemContainerGrid:_getCapacity(player)
    -- Organized / Disorganized no longer change carry weight in this fork; their
    -- effect is now bonus / reduced grid space (see ItemGrid:new). The optional
    -- EnforceCarryWeight sandbox check now uses the raw container capacity.
    return self.inventory:getCapacity()
end

function ItemContainerGrid:validateCapacityRestrictions(item, container, playerObj)
    if item:getContainer() == container then return true end
    if SandboxVars.InventoryTetris.EnforceCarryWeight then
        local capacity = self:_getCapacity(playerObj)
        if item:getUnequippedWeight() + container:getCapacityWeight() > capacity then return false end
        local containerItem = container:getContainingItem()
        if containerItem and containerItem:IsInventoryContainer() then
            local maxItemSize = containerItem:getMaxItemSize()
            if maxItemSize > 0 and maxItemSize < item:getUnequippedWeight() then return false end
        end
    end
    return true
end

function ItemContainerGrid:isItemAllowed(item)
    if self.inventory:getOnlyAcceptCategory() and item:getCategory() ~= self.inventory:getOnlyAcceptCategory() then
        return false
    end
    local player = getSpecificPlayer(self.playerNum)
    if not self:validateCapacityRestrictions(item, self.inventory, player) then return false end
    return TetrisValidation.validateInsert(self.inventory, self.containerDefinition, item)
end

function ItemContainerGrid:canAddItem(item)
    if not self:isItemAllowed(item) then return false end
    for _, grid in ipairs(self.grids) do
        if grid and (grid:canAddItem(item, false) or grid:canAddItem(item, true)) then return true end
    end
    for _, grids in pairs(self.secondaryGrids) do
        for _, grid in ipairs(grids) do
            if grid and (grid:canAddItem(item, false) or grid:canAddItem(item, true)) then return true end
        end
    end
    return false
end

function ItemContainerGrid:refresh()
    self.needsImmediateRefresh = false

    -- Catches items the container is holding but no grid draws - the overflow
    -- list, contents of nested bags - so the X/Y weight readout and encumbrance
    -- agree with the grid instead of mixing scaled and unscaled weights.
    -- Once per container per rescale: anything built after the scaling landed is
    -- already correct, so re-sweeping on every refresh would be pure overhead.
    if FeatherWeight and self._featherGeneration ~= FeatherWeight.getGeneration() then
        self._featherGeneration = FeatherWeight.getGeneration()
        FeatherWeight.normalizeContainer(self.inventory)
    end

    local doPhysics = SandboxVars.InventoryTetris.EnableGravity and self:shouldDoPhysics()
    for _, grid in ipairs(self.grids) do if grid then grid:refresh(doPhysics) end end
    for _, grids in pairs(self.secondaryGrids) do
        for _, grid in ipairs(grids) do if grid then grid:refresh(doPhysics) end end
    end
    self:_updateGridPositions()
    self.lastRefresh = getTimestampMs()
    if doPhysics then self.lastPhysics = self.lastRefresh end
end

function ItemContainerGrid:shouldRefresh()
    if not self.lastRefresh or self.needsImmediateRefresh then return true end
    local delay = self.isPlayerInventory and 100 or GRID_REFRESH_DELAY
    return getTimestampMs() - self.lastRefresh >= delay
end

function ItemContainerGrid:shouldDoPhysics()
    if not self.lastPhysics then return true end
    return getTimestampMs() - self.lastPhysics >= PHYSICS_DELAY
end

function ItemContainerGrid:attemptToInsertItem(item, preferRotated, isDisoraganized)
    for _, grid in ipairs(self.grids) do if grid and grid:_attemptToInsertItem(item, preferRotated, isDisoraganized) then return true end end
    for _, grids in pairs(self.secondaryGrids) do
        for _, grid in ipairs(grids) do if grid and grid:_attemptToInsertItem(item, preferRotated, isDisoraganized) then return true end end
    end
    return false
end

function ItemContainerGrid:insertItem(item, gridX, gridY, gridIndex, isRotated, secondaryTarget)
    local grid = self:getSpecificGrid(gridIndex, secondaryTarget)
    if not grid then return false end
    return grid:insertItem(item, gridX, gridY, isRotated)
end

function ItemContainerGrid:removeItem(item)
    for _, grid in pairs(self.grids) do if grid and grid:removeItem(item) then return true end end
    for _, grids in pairs(self.secondaryGrids) do
        for _, grid in ipairs(grids) do if grid and grid:removeItem(item) then return true end end
    end
    return false
end

function ItemContainerGrid:autoPositionItem(item, isDisorganized)
    for _, grid in ipairs(self.grids) do if grid then grid:removeItem(item) end end
    for _, grids in pairs(self.secondaryGrids) do
        for _, grid in ipairs(grids) do if grid then grid:removeItem(item) end end
    end
    for _, grid in ipairs(self.grids) do
        if grid and grid:_attemptToInsertItem(item, false, isDisorganized) then return true end
    end
    for _, grids in pairs(self.secondaryGrids) do
        for _, grid in ipairs(grids) do
            if grid and grid:_attemptToInsertItem(item, false, isDisorganized) then return true end
        end
    end
    return false
end

function ItemContainerGrid:canItemBeStacked(item, xPos, yPos, gridIndex, secondaryTarget)
    local grid = self:getSpecificGrid(gridIndex, secondaryTarget)
    if not grid then return false end
    return grid:canItemBeStacked(item, xPos, yPos)
end

function ItemContainerGrid:findGridStackByVanillaStack(vanillaStack)
    if not vanillaStack then return nil end
    return self:findStackByItem(vanillaStack.items[1])
end

function ItemContainerGrid:findStackByItem(item)
    if not item then return nil end
    for _, grid in ipairs(self.grids) do
        if grid then
            local gridStack = grid:findStackByItem(item)
            if gridStack then return gridStack, grid end
        end
    end
    for _, grids in pairs(self.secondaryGrids) do
        for _, grid in ipairs(grids) do
            if grid then
                local gridStack = grid:findStackByItem(item)
                if gridStack then return gridStack, grid end
            end
        end
    end
    return nil, nil
end

function ItemContainerGrid:_updateGridPositions()
    self.overflow = {}
    local unpositionedItemData = self:_getUnpositionedItems()
    local isDisorganized = false
    if self.isOnPlayer then
        local player = getSpecificPlayer(self.playerNum)
        isDisorganized = player and player:hasTrait(CharacterTrait.DISORGANIZED)
    end
    table.sort(unpositionedItemData, function(a, b) return a.size < b.size end)
    local allGrids = {}
    for _, grid in ipairs(self.grids) do if grid then table.insert(allGrids, grid) end end
    for _, grids in pairs(self.secondaryGrids) do
        for _, grid in ipairs(grids) do if grid then table.insert(allGrids, grid) end end
    end
    local gridCount = #allGrids
    if gridCount == 0 then return end
    local remainingItemData = {}
    local gridIndex = 1
    for _, itemData in ipairs(unpositionedItemData) do
        gridIndex = self.isOnPlayer and 1 or gridIndex
        local startIndex = gridIndex
        local placedItem = false
        repeat
            local grid = allGrids[gridIndex]
            gridIndex = gridIndex + 1
            if gridIndex > #allGrids then gridIndex = 1 end
            if grid and grid:_acceptUnpositionedItem(itemData.item, isDisorganized) then
                placedItem = true
                break
            end
        until gridIndex == startIndex
        if not placedItem then table.insert(remainingItemData, itemData) end
        -- BUG FIX #2: Removed ZombRand gridIndex randomization so same-type items fill grids in stable order and stack together instead of scattering.
    end
    for _, itemData in ipairs(remainingItemData) do
        local item = itemData.item
        if not self:_stackIntoOverflow(item) then
            local stack = ItemStack.create(0, 0, false, item:getFullType(), TetrisItemCategory.getCategory(item))
            ItemStack.addItem(stack, item)
            table.insert(self.overflow, stack)
        end
    end
    if self.isOnPlayer then
        local unpositionedItemSet = ItemContainerGrid.getUnpositionedItemSetByPlayerNum(self.playerNum)
        if getPlayerHotbar(self.playerNum) then
            for _, unpositionedItemData in ipairs(remainingItemData) do
                unpositionedItemSet[unpositionedItemData.item] = true
            end
        end
    end
end

function ItemContainerGrid:_stackIntoOverflow(item)
    for _, stack in ipairs(self.overflow) do
        if ItemStack.canAddItem(stack, item) then
            ItemStack.addItem(stack, item)
            return true
        end
    end
    return false
end

function ItemContainerGrid:_getUnpositionedItems()
    local positionedItems = self:_getPositionedItems()
    local unpositionedItemData = {}
    local count = 0
    local items = self.inventory:getItems()
    for i = 0, items:size()-1 do
        local item = items:get(i)
        if not positionedItems[item:getID()] and self:_isItemValid(item) then
            local w, h = TetrisItemData.getItemSize(item, false)
            local size = w * h
            table.insert(unpositionedItemData, {item = item, size = size})
            count = count + 1
            if count >= 10 then
                self.needsImmediateRefresh = true
                break
            end
        end
    end
    return unpositionedItemData
end

function ItemContainerGrid:_getPositionedItems()
    local positionedItems = {}
    for _, grid in ipairs(self.grids) do
        if grid then
            local gridData = grid:_getSavedGridData()
            for _, stack in pairs(gridData.stacks) do
                for itemID, _ in pairs(stack.itemIDs) do
                    positionedItems[itemID] = true
                end
            end
        end
    end
    for _, grids in pairs(self.secondaryGrids) do
        for _, grid in ipairs(grids) do
            if grid then
                local gridData = grid:_getSavedGridData()
                for _, stack in pairs(gridData.stacks) do
                    for itemID, _ in pairs(stack.itemIDs) do
                        positionedItems[itemID] = true
                    end
                end
            end
        end
    end
    return positionedItems
end

function ItemContainerGrid:_isItemValid(item)
    return not item:isHidden() and (not self.isPlayerInventory or (not item:isEquipped() and not self:_isItemInHotbar(item)))
end

function ItemContainerGrid:_isItemInHotbar(item)
    if not self.isPlayerInventory then return false end
    local hotbar = getPlayerHotbar(self.playerNum)
    if not hotbar then return false end
    return hotbar:isInHotbar(item)
end

function ItemContainerGrid:refreshSecondaryGrids(forceFull)
    if self.disableSecondaryGrids then return end
    local items = self:getWornItemsWithPockets()
    local displacedStacks = {}
    for target, _ in pairs(self.secondaryGrids) do
        if not items[target] or forceFull then
            local stacks = self:removeSecondaryGrid(target)
            table.insert(displacedStacks, stacks)
        end
    end
    local insertedGrids = {}
    for item, _ in pairs(items) do
        if not self.secondaryGrids[item] then
            local grids = self:addSecondaryGrid(item)
            table.insert(insertedGrids, grids)
        end
    end
    if #displacedStacks == 1 and #insertedGrids == 1 then
        local displacedStacks = displacedStacks[1]
        local insertedGrids = insertedGrids[1]
        for _, stack in ipairs(displacedStacks) do
            local grid = insertedGrids[stack.gridIndex]
            if grid then
                stack.gridIndex = nil
                grid:_tryInsertStack_premade(stack, stack.x, stack.y, stack.isRotated)
            end
        end
    end
end

function ItemContainerGrid:getWornItemsWithPockets()
    local player = getSpecificPlayer(self.playerNum)
    local wornItems = player:getWornItems()
    local items = {}
    for i=0, wornItems:size()-1 do
        local item = wornItems:get(i):getItem()
        if self:_hasPockets(item) then
            items[item] = true
        end
    end
    return items
end

function ItemContainerGrid:_hasPockets(item)
    return not item:isHidden() and TetrisPocketData.getPocketDefinition(item) ~= nil
end

function ItemContainerGrid:addOnSecondaryGridsAdded(obj, callback)
    self._onSecondaryGridsAdded[obj] = callback
end

function ItemContainerGrid:removeOnSecondaryGridsAdded(obj)
    self._onSecondaryGridsAdded[obj] = nil
end

function ItemContainerGrid:addOnSecondaryGridsRemoved(obj, callback)
    self._onSecondaryGridsRemoved[obj] = callback
end

function ItemContainerGrid:removeOnSecondaryGridsRemoved(obj)
    self._onSecondaryGridsRemoved[obj] = nil
end

function ItemContainerGrid:addSecondaryGrid(secondaryTarget)
    local grids = self:createSecondaryGrids(secondaryTarget)
    self.secondaryGrids[secondaryTarget] = grids
    for obj, callback in pairs(self._onSecondaryGridsAdded) do
        callback(obj, secondaryTarget, grids)
    end
    return grids
end

function ItemContainerGrid:removeSecondaryGrid(secondaryTarget)
    local stacks = {}
    local grids = self.secondaryGrids[secondaryTarget]
    for _, grid in ipairs(grids) do
        local gridStacks = grid:getStacks()
        for _, stack in ipairs(gridStacks) do
            stack.gridIndex = grid.gridIndex
            table.insert(stacks, stack)
        end
        grid:deleteGridData()
    end
    self.secondaryGrids[secondaryTarget] = nil
    for obj, callback in pairs(self._onSecondaryGridsRemoved) do
        callback(obj, secondaryTarget)
    end
    return stacks
end

function ItemContainerGrid:onClothingUpdated()
    if self.player:isDead() then return end
    self:refreshSecondaryGrids()
end

-- Safe B42 OnTick handler (fixes line 804 error)
if Events.OnTick then
    Events.OnTick.Add(function()
        for playerNum, grid in pairs(ItemContainerGrid._playerMainGrids) do
            local player = getSpecificPlayer(playerNum)
            -- B42.20 exposes IsoPlayer:isNpc().  The old isNPC probe called a
            -- missing method every tick; even behind pcall that still fed the
            -- client error counter and could prevent the inventory UI refresh
            -- path from completing.
            if not player or player:isDead() or player:isNpc() then
                ItemContainerGrid._playerMainGrids[playerNum] = nil
                ItemContainerGrid._unpositionedItemSetsByPlayer[playerNum] = nil
            elseif grid and grid:shouldRefresh() then
                pcall(function() grid:refresh() end)
            end
        end

        for playerNum, grids in pairs(ItemContainerGrid._gridCache) do
            if grids then
                for k in pairs(grids) do
                    grids[k] = nil
                end
            end
        end
    end)
end

return ItemContainerGrid
