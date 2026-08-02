local TetrisItemData = require("InventoryTetris/Data/TetrisItemData")
local TetrisItemCategory = require("InventoryTetris/Data/TetrisItemCategory")
local TetrisValidation = require("InventoryTetris/Data/TetrisValidation")
local ItemStack = require("InventoryTetris/Model/ItemStack")

-- The primary model for the inventory grid.
-- This class is responsible for managing the grid data, item stacks, and search sessions.

---@class ItemGrid
---@field containerGrid ItemContainerGrid
---@field containerDefinition ContainerGridDefinition
---@field gridDefinition GridDefinition
---@field gridIndex number
---@field inventory ItemContainer
---@field isPlayerInventory boolean
---@field secondaryTarget InventoryItem
---@field isOnPlayer boolean
---@field isFloor boolean
---@field width number
---@field height number
---@field gridKey string
---@field isProxInv boolean
---@field isCorpse boolean
local ItemGrid = {}

local PROX_INV_TYPE = "proxInv"

-- MP FIX (grid wipe): how long a stack whose items cannot be resolved on the
-- client (item in transit, vehicle/world contents still streaming, sync race)
-- is kept in the grid data before it is treated as confirmed gone. Without
-- this grace, a transient refresh could strip stacks and the unconditional
-- re-transmit would wipe the placement data server-side for every player.
local TETRIS_MISSING_STACK_GRACE_MS = 30000

---@param containerGrid ItemContainerGrid
---@param gridIndex number
---@param inventory ItemContainer
---@param containerDefinition ContainerGridDefinition
---@param gridDefinition GridDefinition
---@param isPlayerInventory boolean
---@param secondaryTarget InventoryItem?
---@return ItemGrid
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

function ItemGrid:new(containerGrid, gridIndex, inventory, containerDefinition, gridDefinition, isPlayerInventory, secondaryTarget)
    local o = {}
    setmetatable(o, self)
    self.__index = self

    o.containerGrid = containerGrid
    o.containerDefinition = containerDefinition
    o.gridDefinition = gridDefinition
    o.gridIndex = gridIndex
    o.inventory = inventory
    o.isPlayerInventory = isPlayerInventory
    o.secondaryTarget = secondaryTarget

    o.isOnPlayer = o.isPlayerInventory or isItemInPlayerInventory(inventory:getContainingItem())
    o.isFloor = containerDefinition.trueType == "floor"

    -- All grid-size tuning lives in shared/InventoryTetris/TetrisMPConfig.lua and
    -- is mirrored by sandbox options. secondaryTarget marks worn-clothing pocket
    -- grids, which get their own bonus (pockets are lots of tiny 1x1 grids, so a
    -- shared bonus with backpacks makes trousers absurd).
    local dimBonus = TetrisContainerData.getGridDimBonus(inventory, secondaryTarget)
    o.width = TetrisMPConfig.applyDimBonus(o.gridDefinition.size.width, dimBonus)
    o.height = TetrisMPConfig.applyDimBonus(o.gridDefinition.size.height, dimBonus)

    -- Organized / Disorganized now grant or remove grid space (this fork), instead
    -- of tweaking carry weight. Only affects containers held by the player.
    if o.isOnPlayer then
        local player = getSpecificPlayer(containerGrid.playerNum)
        if player then
            local traitBonus = 0
            if player:hasTrait(CharacterTrait.ORGANIZED) then
                traitBonus = TetrisMPConfig.get("ORGANIZED_GRID_BONUS")
            elseif player:hasTrait(CharacterTrait.DISORGANIZED) then
                traitBonus = -TetrisMPConfig.get("DISORGANIZED_GRID_PENALTY")
            end

            if traitBonus ~= 0 then
                o.width = TetrisMPConfig.applyDimBonus(o.width, traitBonus)
                o.height = TetrisMPConfig.applyDimBonus(o.height, traitBonus)
            end
        end
    end

    o.gridKey = gridIndex .. (secondaryTarget and tostring(secondaryTarget) or "")
    o.isProxInv = containerDefinition.trueType == PROX_INV_TYPE
    o.isCorpse = instanceof(o.inventory:getParent(), "IsoDeadBody")

    if o.isFloor then
        self._floorModData = {}
    end

    if o.isProxInv then
        self._proxData = {}
    end

    o:refresh()
    return o
end

---@param x number
---@param y number
---@param playerNum number
---@return ItemStack?
function ItemGrid:getStack(x, y, playerNum)
    local stack = nil
    if self.stackMap[x] then
        stack = self.stackMap[x][y]
    end

    if stack then
        if not self:_validateStackIsSearched(stack, playerNum) then
            return nil
        end

        if SandboxVars.InventoryTetris.EnableGravity and self:isStackBuried(stack) then
            return nil
        end
    end

    return stack
end

function ItemGrid:getStacksInArea(x1, y1, x2, y2, playerNum)
    local stacks = {}
    for x=x1,x2 do
        for y=y1,y2 do
            local stack = self:getStack(x, y, playerNum)
            if stack then
                table.insert(stacks, stack)
            end
        end
    end
    return stacks
end

function ItemGrid:getStackInternal(x, y)
    if self.stackMap[x] then
        return self.stackMap[x][y]
    end
    return nil
end

function ItemGrid:getStacks()
    return self.persistentData.stacks
end

function ItemGrid:findStackByItem(item)
    for _, stack in ipairs(self.persistentData.stacks) do
        if ItemStack.containsItem(stack, item) then
            return stack
        end
    end
    return nil
end

function ItemGrid:containsStack(stack)
    for _, s in ipairs(self.persistentData.stacks) do
        if s == stack then
            return true
        end
    end
    return false
end

---@param item InventoryItem
function ItemGrid:insertItem(item, xPos, yPos, isRotated)
    if item:getContainer() ~= self.inventory then
        return false
    end
    if not self.isProxInv and not TetrisValidation.validateInsert(self.inventory, self.containerDefinition, item) then
        return false
    end

    if not self:_isInBounds(xPos, yPos) then
        return false
    end

    local stack = self.stackMap[xPos][yPos]
    if stack then
        if not ItemStack.canAddItem(stack, item) then 
            return false 
        end
        ItemStack.addItem(stack, item)
        self:_sendModData()
        return true
    else
        local w, h = TetrisItemData.getItemSize(item, isRotated)
        if not self:_isAreaFree(xPos, yPos, w, h) then
            return false
        end
        self:_insertStack(xPos, yPos, item, isRotated)
        return true
    end
end

function ItemGrid:removeItem(item)
    for _, stack in ipairs(self.persistentData.stacks) do
        if ItemStack.containsItem(stack, item) then
            ItemStack.removeItem(stack, item)
            if stack.count == 0 then
                self:_removeStack(stack)
            end

            self:_sendModData()
            return true
        end
    end

    return false
end

function ItemGrid:moveStack(stack, x, y, isRotated)
    local item = ItemStack.getFrontItem(stack, self.inventory)

    local w, h = TetrisItemData.getItemSize(item, isRotated)
    if not self:_isAreaFree(x, y, w, h, {[stack] = true}) then
        return false
    end

    self:_removeStack(stack)
    self:_insertStack_premade(stack, x, y, isRotated)

    self:_sendModData()
    return true
end

function ItemGrid:gatherSameItems(stack)
    if self.isProxInv then return end

    -- Pull all the items from other stacks into this one
    local targetItem = ItemStack.getFrontItem(stack, self.inventory)

    -- Compile a list of all stacks of the same item
    local stacksToGather = {}
    for _, s in ipairs(self.persistentData.stacks) do
        if s ~= stack and ItemStack.isSameType(s, targetItem) then
            table.insert(stacksToGather, s)
        end
    end

    -- Sort by count, ascending
    table.sort(stacksToGather, function(a, b) return a.count < b.count end)

    -- Gather the items, taking from the smallest stacks first
    for _, s in ipairs(stacksToGather) do
        for itemId, _ in pairs(s.itemIDs) do
            local item = self.inventory:getItemWithID(itemId)

            if not ItemStack.canAddItem(stack, item) then
                break
            end

            ItemStack.removeItem(s, item)
            ItemStack.addItem(stack, item)

            if s.count == 0 then
                self:_removeStack(s)
            end
        end
    end

    self:_sendModData()
end

function ItemGrid:_insertStack(xPos, yPos, item, isRotated)
    local stack = ItemStack.create(xPos, yPos, isRotated, item:getFullType(), TetrisItemCategory.getCategory(item))
    ItemStack.addItem(stack, item)
    table.insert(self.persistentData.stacks, stack)

    if self._directWriteStackMap then -- Optimization during grid creation
        local w,h = TetrisItemData.getItemSize(item, isRotated)
        for x=xPos,xPos+w-1 do
            for y=yPos,yPos+h-1 do
                self.stackMap[x][y] = stack
            end
        end
    else
        self:_rebuildStackMap() -- Prefer full rebuilds for safety
    end
    self:_sendModData()
end

function ItemGrid:_tryInsertStack_premade(stack, x, y, isRotated)
    local item = ItemStack.getFrontItem(stack, self.inventory)
    local w, h = TetrisItemData.getItemSize(item, isRotated)
    if not self:_isAreaFree(x, y, w, h, {[stack] = true}) then
        return false
    end

    self:_removeStack(stack)
    self:_insertStack_premade(stack, x, y, isRotated)
    return true
end

function ItemGrid:_insertStack_premade(stack, x, y, isRotated)
    stack.x = x
    stack.y = y
    stack.isRotated = isRotated
    stack.inventory = self.inventory

    table.insert(self.persistentData.stacks, stack)
    self:_rebuildStackMap()
    self:_sendModData()
end

function ItemGrid:_removeStack(stack)
    -- MP FIX (grid wipe): this removal is deliberate (item left the container,
    -- stack emptied, stack moved). Flag the signature so the server merge
    -- honors it instead of resurrecting the stack as stale-clobber protection.
    self._tetrisDroppedStacks = self._tetrisDroppedStacks or {}
    self._tetrisDroppedStacks[self:_stackSignature(stack)] = true

    for i, s in ipairs(self.persistentData.stacks) do
        if s == stack then
            table.remove(self.persistentData.stacks, i)
            self:_rebuildStackMap()
            self:_sendModData()
            return
        end
    end
end

function ItemGrid:_isAreaFree(xPos, yPos, w, h, ignoreStacks)
    if not self:_isInBounds(xPos, yPos) or not self:_isInBounds(xPos+w-1, yPos+h-1) then
        return false
    end
    
    for x=xPos,xPos+w-1 do
        for y=yPos,yPos+h-1 do
            local stack = self.stackMap[x][y]
            if stack and (not ignoreStacks or not ignoreStacks[stack]) then
                return false
            end
        end
    end
    return true
end

function ItemGrid:_isInBounds(x, y)
    return x >= 0 and x < self.width and y >= 0 and y < self.height
end

function ItemGrid:_isItemInBounds(item, stack)
    local w, h = TetrisItemData.getItemSize(item, stack.isRotated)
    return self:_isInBounds(stack.x, stack.y) and self:_isInBounds(stack.x+w-1, stack.y+h-1)
end

function ItemGrid:canAddItem(item, isRotated)
    if self.isFloor then
        return true;
    end

    for _, stack in ipairs(self.persistentData.stacks) do
        if ItemStack.canAddItem(stack, item) then
            return true
        end
    end

    local w, h = TetrisItemData.getItemSize(item, isRotated)
    for x=0,self.width-w do
        for y=0,self.height-h do
            if self:_isAreaFree(x, y, w, h) then
                return true
            end
        end
    end

    return false
end

function ItemGrid:canAddItemAt(item, x, y, isRotated)
    local stack = self:getStackInternal(x,y)
    if stack and ItemStack.canAddItem(stack, item) then
        return true
    end

    local w, h = TetrisItemData.getItemSize(item, isRotated)
    return self:_isAreaFree(x, y, w, h)
end

function ItemGrid:doesItemFit(item, xPos, yPos, isRotated)
    local ignoreStack = {[self:findStackByItem(item)] = true}

    local w, h = TetrisItemData.getItemSize(item, isRotated)
    return self:_isAreaFree(xPos, yPos, w, h, ignoreStack)
end

function ItemGrid:doesItemFitAnywhere(item, w, h, ignoreStacks)
    for x=0,self.width-w do
        for y=0,self.height-h do
            if self:_isAreaFree(x, y, w, h, ignoreStacks) then
                return true
            end
        end
    end
    return false
end

function ItemGrid:canItemBeStacked(item, xPos, yPos)
    local stack = self:getStackInternal(xPos, yPos)
    if stack then
        return ItemStack.canAddItem(stack, item)
    end
    return false
end

function ItemGrid:willStackOverlapSelf(stack, newX, newY, isRotated)
    local w, h = TetrisItemData.getItemSize(ItemStack.getFrontItem(stack, self.inventory), isRotated)
    for x=newX, newX+w-1 do
        for y=newY, newY+h-1 do
            if self.stackMap[x][y] == stack then
                return true
            end
        end
    end
    return false
end

function ItemGrid:hasFreeSlot()
    for x=0,self.width-1 do
        for y=0,self.height-1 do
            if not self.stackMap[x][y] then
                return true
            end
        end
    end
    return false
end

function ItemGrid:_attemptToStackItem(item)
    for _, stack in ipairs(self.persistentData.stacks) do
        if ItemStack.canAddItem(stack, item) then
            ItemStack.addItem(stack, item)
            self:_sendModData()
            return true
        end
    end
    return false
end

function ItemGrid:_attemptToInsertItem(item, preferRotated, isDisorganized)
    if not self.isProxInv and not TetrisValidation.validateInsert(self.inventory, self.containerDefinition, item) then
        return false
    end

    preferRotated = preferRotated or false

    if not isDisorganized or TetrisItemData.isAlwaysStacks(item) then
        if self:_attemptToStackItem(item) then
            return true
        end
    end

    if not self:hasFreeSlot() then
        return false
    end

    if isDisorganized then
        preferRotated = ZombRand(0, 2) == 0
    end

    local w, h = TetrisItemData.getItemSize(item, preferRotated)
    local useShuffle = isDisorganized
    if self:_attemptToInsertItem_outerLoop(item, w, h, preferRotated, useShuffle) then
        return true
    end
    if self:_attemptToInsertItem_outerLoop(item, h, w, not preferRotated, useShuffle) then
        return true
    end
    return false
end

function ItemGrid:_attemptToInsertItem_outerLoop(item, w, h, isRotated, shuffleMode)
    local startY = shuffleMode and ZombRand(0, self.height-h+1) or (SandboxVars.InventoryTetris.EnableGravity and self.height-h or 0)
    local startX = shuffleMode and ZombRand(0, self.width-w+1) or 0
    
    local loopForward = not shuffleMode or ZombRand(0, 2) == 0

    if loopForward then
        for y=0,self.height-h do
            for x=0,self.width-w do
                local xPos = (x + startX) % self.width
                local yPos = (y + startY) % self.height
                if self:_attemptToInsertItem_innerLoop(item, w, h, xPos, yPos, isRotated) then
                    return true
                end
            end
        end
    else
        for y=self.height-h,0,-1 do
            for x=self.width-w,0,-1 do
                local xPos = (x + startX) % self.width
                local yPos = (y + startY) % self.height
                if self:_attemptToInsertItem_innerLoop(item, w, h, xPos, yPos, isRotated) then
                    return true
                end
            end
        end
    end

    return false
end

function ItemGrid:_attemptToInsertItem_innerLoop(item, w, h, xPos, yPos, isRotated)
    local stack = self:getStackInternal(xPos, yPos)
    if stack and ItemStack.canAddItem(stack, item) then
        ItemStack.addItem(stack, item)
        self:_sendModData()
        return true
    end

    if self:_isAreaFree(xPos, yPos, w, h) then
        self:_insertStack(xPos, yPos, item, isRotated)
        self:_sendModData()
        return true
    end
end

function ItemGrid:refresh(doPhysics)
    self.persistentData = self:_getSavedGridData() -- Reload incase the modData has changed from a mp sync
    self:tetrisHealSearchLog()
    self:_validateAndCleanStacks(self.persistentData)
    self:_rebuildStackMap(doPhysics)
end

-- MP FIX (search revert): if this player has searched this grid locally but the
-- reloaded ModData copy is missing the entry (clobbered by another writer),
-- restore it and re-broadcast, throttled so we do not ping-pong with the
-- concurrent writer.
function ItemGrid:tetrisHealSearchLog()
    if not isClient() then
        return
    end

    local playerNum = self.containerGrid and self.containerGrid.playerNum or 0
    if not self:_isLocallySearched(playerNum) then
        return
    end

    local uuid = self._getPlayerUUID(playerNum)
    if self.persistentData.searchLog and self.persistentData.searchLog[uuid] then
        return
    end

    if not self.persistentData.searchLog then
        self.persistentData.searchLog = {}
    end
    self.persistentData.searchLog[uuid] = true

    local now = getTimestampMs()
    if now - (self._tetrisLastSearchHealMs or 0) >= SEARCH_HEAL_COOLDOWN_MS then
        self._tetrisLastSearchHealMs = now
        self:_sendModData()
        debugSearch("healed searchLog after mp clobber", "grid=" .. tostring(getLocalSearchKey(self)))
    end
end

function ItemGrid:_validateAndCleanStacks(persistentGridData)
    if not persistentGridData.stacks then
        persistentGridData.stacks = {}
    end

    -- MP FIX (grid wipe): reset the changed-tracking flags before each
    -- validation run. _validateStackList sets them when it actually modified
    -- the stack list, so _sendModData is only called when something really
    -- changed instead of re-broadcasting the whole container on every refresh.
    self._tetrisValidationChanged = false
    self._tetrisDroppedStacks = {}

    persistentGridData.stacks = self:_validateStackList(persistentGridData.stacks)

    -- MP FIX (grid wipe): only re-broadcast when validation actually changed
    -- the stack list. _sendModData attaches any _tetrisDroppedStacks that were
    -- recorded during the run, so the strip is deliberate on the server too.
    if self._tetrisValidationChanged then
        self:_sendModData()
    end
end

-- MP FIX (grid wipe): builds a stable signature for a stack so deliberate
-- removals can be transmitted to the server. Mirrors the signature the server
-- builds in TetrisServer.lua. Includes the container type and grid index so
-- two containers of the same vehicle / bag can never collide.
function ItemGrid:_stackSignature(stack)
    local invType = self.secondaryTarget and self.secondaryTarget:getID()
        or (self.containerDefinition and self.containerDefinition.trueType)
        or self.inventory:getType()
    return tostring(invType) .. "|" .. tostring(self.gridIndex) .. "|"
        .. tostring(stack and stack.x) .. ":" .. tostring(stack and stack.y) .. "|"
        .. tostring(stack and stack.isRotated == true and 1 or 0) .. "|"
        .. tostring(stack and stack.itemType)
end

-- Fully rebuilds the stack list
-- Unfortunate requirement due to lack of inventory events
function ItemGrid:_validateStackList(stacks, skipBounds)
    local seenItemIDs = {}
    local badItemIDs = {}
    local badStacks = {}
    local missingStacks = {}
    local now = getTimestampMs()

    for _,stack in ipairs(stacks) do
        for itemID, _ in pairs(stack.itemIDs) do
            if seenItemIDs[itemID] then
                badItemIDs[itemID] = true
                badStacks[stack] = true
            end

            local item = self.inventory:getItemWithID(itemID)
            if not item then
                -- MP FIX (grid wipe): an unresolvable item ID is NOT a reason to
                -- drop the stack on the client. In MP the container contents can
                -- legitimately be missing for a short window (vehicle contents
                -- streaming in, item in transit, world ModData not yet applied).
                -- Track it as "missing" so it can be handled with a grace period
                -- instead of being stripped and re-broadcast as a wipe.
                if isClient() then
                    missingStacks[stack] = true
                else
                    badStacks[stack] = true
                end
            elseif not self.containerGrid:_isItemValid(item) then
                badStacks[stack] = true
            end

            seenItemIDs[itemID] = true
        end
    end

    local validatedStacks = {}
    for _,stack in ipairs(stacks) do
        if not badStacks[stack] and not missingStacks[stack] and (skipBounds or self:_isInBounds(stack.x, stack.y)) then
            -- Healthy stack. Clear any outstanding missing-since timestamp so
            -- the next refresh does not double-count the resolution delay.
            if self._tetrisMissingStackSince then
                self._tetrisMissingStackSince[stack] = nil
            end
            table.insert(validatedStacks, stack)
        elseif badStacks[stack] then
            local newStack = ItemStack.copyWithoutItems(stack)

            for itemID, _ in pairs(stack.itemIDs) do
                local item = self.inventory:getItemWithID(itemID)
                if not badItemIDs[itemID] and item and self.containerGrid:_isItemValid(item) and self:_isItemInBounds(item, newStack) then
                    ItemStack.addItem(newStack, item)
                end
            end

            if newStack.count > 0 then
                table.insert(validatedStacks, newStack)
            else
                -- Stack became empty: real change, flag for re-transmit. The
                -- signature is also flagged so the server merge treats the
                -- removal as deliberate instead of resurrecting the stack.
                self._tetrisDroppedStacks = self._tetrisDroppedStacks or {}
                self._tetrisDroppedStacks[self:_stackSignature(stack)] = true
                self._tetrisValidationChanged = true
            end
        elseif missingStacks[stack] then
            -- MP FIX (grid wipe): keep the stack untouched while its items are
            -- temporarily unresolvable. Only strip it once the item has been
            -- missing for the full grace period - by then it is confirmed gone
            -- (moved out, deleted), and the removal is flagged to the server so
            -- the strip is treated as deliberate, not as a stale-writer clobber.
            if not self._tetrisMissingStackSince then
                self._tetrisMissingStackSince = {}
            end

            local firstMissing = self._tetrisMissingStackSince[stack]
            if not firstMissing then
                firstMissing = now
                self._tetrisMissingStackSince[stack] = now
            end

            if now - firstMissing >= TETRIS_MISSING_STACK_GRACE_MS then
                self._tetrisMissingStackSince[stack] = nil
                self._tetrisDroppedStacks[self:_stackSignature(stack)] = true
                self._tetrisValidationChanged = true
            else
                table.insert(validatedStacks, stack)
            end
        else
            -- Out of bounds but otherwise valid: rebuild (existing behavior).
            local newStack = ItemStack.copyWithoutItems(stack)

            for itemID, _ in pairs(stack.itemIDs) do
                local item = self.inventory:getItemWithID(itemID)
                if not badItemIDs[itemID] and item and self.containerGrid:_isItemValid(item) and self:_isItemInBounds(item, newStack) then
                    ItemStack.addItem(newStack, item)
                end
            end

            if newStack.count > 0 then
                table.insert(validatedStacks, newStack)
            else
                self._tetrisDroppedStacks = self._tetrisDroppedStacks or {}
                self._tetrisDroppedStacks[self:_stackSignature(stack)] = true
                self._tetrisValidationChanged = true
            end
        end
    end

    return validatedStacks
end


function ItemGrid:_rebuildStackMap(doPhysics)
    local stackMap = {}
    for x=0, self.width-1 do
        stackMap[x] = {}
    end

    for _,stack in ipairs(self.persistentData.stacks) do
        local item = ItemStack.getFrontItem(stack, self.inventory)
        if item then
            local w, h = TetrisItemData.getItemSize(item, stack.isRotated)
            for x=stack.x,stack.x+w-1 do
                for y=stack.y,stack.y+h-1 do
                    if self:_isInBounds(x, y) then
                        stackMap[x][y] = stack
                    end
                end
            end
        end
    end

    self.stackMap = stackMap
    if doPhysics then
        self:physicsUpdate()
    end
end

-- For the optional gravity feature
function ItemGrid:physicsUpdate()
    local processedStacks = {}
    local ignoreMap = {}

    for y=self.height-2, 0, -1 do -- Skip the bottom row because it can't fall
        for x=0, self.width - 1 do
            local stack = self:getStackInternal(x, y)
            if stack and not processedStacks[stack] then
                ignoreMap[stack] = true

                local item = ItemStack.getFrontItem(stack, self.inventory)
                if item then
                    local w, h = TetrisItemData.getItemSize(item, stack.isRotated)                    
                    local canFall = self:_isAreaFree(stack.x, stack.y+1, w, h, ignoreMap)
                    if canFall then
                        self:_physicsFallPreValidated(stack, w, h)
                        self:_sendModData()
                    end
                    processedStacks[stack] = true
                end

                ignoreMap[stack] = nil
            end
        end
    end
end

function ItemGrid:_physicsFallPreValidated(stack, w, h)
    -- MP FIX (grid wipe): the fall changes the stack's position, which changes
    -- its signature. Flag the old position so the server merge does not keep
    -- resurrecting a ghost stack at the pre-fall spot.
    self._tetrisDroppedStacks = self._tetrisDroppedStacks or {}
    self._tetrisDroppedStacks[self:_stackSignature(stack)] = true

    local item = ItemStack.getFrontItem(stack, self.inventory)
    for x=stack.x,stack.x+w-1 do
        for y=stack.y,stack.y+h-1 do
            self.stackMap[x][y] = nil
        end
    end

    stack.y = stack.y + 1
    for x=stack.x,stack.x+w-1 do
        for y=stack.y,stack.y+h-1 do
            self.stackMap[x][y] = stack
        end
    end
end

-- Determines if the stack is buried beneath other stacks when using gravity mode
function ItemGrid:isStackBuried(stack)
    local item = ItemStack.getFrontItem(stack, self.inventory)
    if item then
        local w, h = TetrisItemData.getItemSize(item, stack.isRotated)
        for x=stack.x,stack.x+w-1 do
            if self:_isInBounds(x, stack.y-1) then
                local otherStack = self.stackMap[x][stack.y-1]
                if otherStack then
                    return true
                end
            end
        end
    end
    return false
end

-- TODO: Either remove this method or make it batch several items at once with minimal checks
function ItemGrid:_acceptUnpositionedItem(item, isDisorganized)
    self._directWriteStackMap = true
    local result = self:_attemptToInsertItem(item, false, isDisorganized)
    self._directWriteStackMap = false
    return result
end

function ItemGrid:isEmpty()
    return #self.persistentData.stacks == 0
end


-- Search Session Logic
-- When using search mode we keep the contents of the grid hidden until the player performs a search

-- Searches are not saved, they are kept in memory
-- Sessions track the progress of a search and which items have been revealed
-- Only the completion of a search is saved permanently
ItemGrid._searchSessions = {}

-- MP FIX (search revert): search completion used to live ONLY in the shared
-- container ModData (persistentData.searchLog). MP syncs replace the whole
-- gridContainers table last-write-wins, so any concurrent write to the same
-- container (another player looting, a stale relay) wiped the local searchLog
-- entry and reverted the grid to question marks right after a search. Keep a
-- client-local completion overlay and treat the ModData copy as best-effort
-- shared state that gets self-healed on refresh.
ItemGrid._localSearchCompletion = ItemGrid._localSearchCompletion or {}

local SEARCH_HEAL_COOLDOWN_MS = 5000

local DEBUG_SEARCH = false

local function debugSearch(...)
    if not DEBUG_SEARCH then
        return
    end

    local msg = "[INVENTORY_TETRISP][SearchMPFix]"
    for i = 1, select("#", ...) do
        msg = msg .. " " .. tostring(select(i, ...))
    end
    print(msg)
end

local function getLocalSearchKey(grid)
    return grid.gridKey or (tostring(grid.gridIndex) .. tostring(grid.secondaryTarget or ""))
end

function ItemGrid:_isLocallySearched(playerNum)
    if not playerNum then
        return false
    end

    local perInventory = ItemGrid._localSearchCompletion[playerNum]
    if not perInventory then
        return false
    end

    local perGrid = perInventory[self.inventory]
    if not perGrid then
        return false
    end

    return perGrid[getLocalSearchKey(self)] == true
end

-- Didn't foresee the community modding in custom containers with so many grids, but I like the enthusiasm (used to be 10)
ItemGrid.SESSION_MEMORY_LIMIT = 100

local DISABLE_BODY_SEARCH = 1
local SOME_BODY_SEARCH = 2
local ENABLE_BODY_SEARCH = 3

function ItemGrid:isUnsearched(playerNum)
    if not SandboxVars.InventoryTetris.EnableSearch then
        return false
    end

    if self.isCorpse and SandboxVars.InventoryTetris.SearchBodies == DISABLE_BODY_SEARCH then
        return false
    end

    if self.isPlayerInventory or self.isFloor then
        return false
    end

    -- MP FIX (search revert): the local completion overlay survives ModData
    -- clobbering, so a search stays completed for this player no matter what
    -- other writers do to the shared container ModData.
    if self:_isLocallySearched(playerNum) then
        return false
    end

    local uuid = self._getPlayerUUID(playerNum)

    if not self.persistentData.searchLog then
        self.persistentData.searchLog = {}
    end

    return not self.persistentData.searchLog[uuid]
end

function ItemGrid._getSearchSession(playerNum, grid)
    if not ItemGrid._searchSessions[playerNum] then
        ItemGrid._searchSessions[playerNum] = {}
    end

    if not ItemGrid._searchSessions[playerNum][grid.inventory] then
        if grid.isCorpse and SandboxVars.InventoryTetris.SearchBodies == SOME_BODY_SEARCH then
            return ItemGrid._createAndCacheSession(playerNum, grid)
        end
        return nil
    end

    return ItemGrid._searchSessions[playerNum][grid.inventory][grid.gridIndex]
end

function ItemGrid._getOrCreateSearchSession(playerNum, grid)
    local existingSession = ItemGrid._getSearchSession(playerNum, grid)
    if existingSession then
        return existingSession
    end

    return ItemGrid._createAndCacheSession(playerNum, grid)
end

function ItemGrid._findAllEquippedItems(grid, session)
    local stacks = grid:getStacks()
    for _, stack in ipairs(stacks) do
        local item = ItemStack.getFrontItem(stack, grid.inventory)
        if item and item:isEquipped() then
            session.searchedStackIDs[item:getID()] = true
        end
    end
end

function ItemGrid._createAndCacheSession(playerNum, grid)
    local sessions = ItemGrid._searchSessions[playerNum]
    if not sessions[grid.inventory] then
        sessions[grid.inventory] = {}
    end

    sessions[grid.inventory][grid.gridIndex] = ItemGrid._createSearchSession(grid)
    table.insert(sessions, sessions[grid.inventory][grid.gridIndex])

    if #sessions > ItemGrid.SESSION_MEMORY_LIMIT then
        local session = sessions[1]
        table.remove(sessions, 1)
        sessions[session.inventory] = nil
    end

    return sessions[grid.inventory][grid.gridIndex]
end

function ItemGrid._createSearchSession(grid)
    local session = {}
    session.inventory = grid.inventory
    session.gridIndex = grid.gridIndex
    session.isGridRevealed = false
    session.searchedStackIDs = {}
    session.progressTicks = 0

    if grid.isCorpse and SandboxVars.InventoryTetris.SearchBodies == SOME_BODY_SEARCH then
        session.isGridRevealed = true
        ItemGrid._findAllEquippedItems(grid, session)
    end

    return session
end

function ItemGrid:getSearchSession(playerNum)
    return ItemGrid._getSearchSession(playerNum, self)
end

function ItemGrid:resetSearchTimer(playerNum)
    local session = ItemGrid._getSearchSession(playerNum, self)
    if session then
        session.lastUpdateTime = nil
    end
end

local TIME_PER_TICK_MS = 1000 / 60
function ItemGrid:updateSearch(player, playerNum)
    local session = ItemGrid._getOrCreateSearchSession(playerNum, self)

    if self:isEmpty() then
        session.isGridRevealed = true
        return true
    end

    local searchTime = SandboxVars.InventoryTetris.SearchTime
    if player:hasTrait(CharacterTrait.ALL_THUMBS) then
        searchTime = searchTime * 1.5
    elseif player:hasTrait(CharacterTrait.DEXTROUS) then
        searchTime = searchTime * 0.66
    end

    local lastTime = session.lastUpdateTime or getTimestampMs()
    local currentTime = getTimestampMs()

    local progress = (currentTime - lastTime) / TIME_PER_TICK_MS -- This used to be tied to framerate so might as well base this on 60fps
    if progress < 1 then
        session.lastUpdateTime = session.lastUpdateTime or currentTime
        return false
    end

    progress = math.floor(progress)

    local progressTicks = session.progressTicks + progress
    session.lastUpdateTime = session.lastUpdateTime + (progress * TIME_PER_TICK_MS)

    if not session.isGridRevealed and progressTicks >= (searchTime * 2) then
        progressTicks = progressTicks - (searchTime * 2)
        session.isGridRevealed = true
    end

    if not session.isGridRevealed then
        session.progressTicks = progressTicks
        return false
    end

    local stacks = self:getStacks()
    local i = 1
    while progressTicks >= searchTime do
        if i > #stacks then
            break
        end

        while i <= #stacks do
            local stack = stacks[i]
            i = i + 1
            
            local frontItem = ItemStack.getFrontItem(stack, self.inventory)
            local frontItemID = frontItem and frontItem:getID() or nil
            if frontItemID and not session.searchedStackIDs[frontItemID] then
                session.searchedStackIDs[frontItemID] = true
                progressTicks = progressTicks - searchTime
                break
            end
        end
    end

    local allSearched = true

    for j=i, #stacks do
        local stack = stacks[j]
        local frontItem = ItemStack.getFrontItem(stack, self.inventory)
        local frontItemID = frontItem and frontItem:getID() or nil
        if frontItemID and not session.searchedStackIDs[frontItemID] then
            allSearched = false
            break
        end
    end

    session.progressTicks = progressTicks
    return allSearched
end

function ItemGrid:completeSearch(playerNum)
    if not self:isUnsearched(playerNum) then
        return
    end

    -- MP FIX (search revert): remember the completion locally so a ModData
    -- clobber cannot revert the grid to question marks.
    if not ItemGrid._localSearchCompletion[playerNum] then
        ItemGrid._localSearchCompletion[playerNum] = {}
    end
    if not ItemGrid._localSearchCompletion[playerNum][self.inventory] then
        ItemGrid._localSearchCompletion[playerNum][self.inventory] = {}
    end
    ItemGrid._localSearchCompletion[playerNum][self.inventory][getLocalSearchKey(self)] = true

    local uuid = self._getPlayerUUID(playerNum)
    if not self.persistentData.searchLog then
        self.persistentData.searchLog = {}
    end

    self.persistentData.searchLog[uuid] = true
    self:_sendModData()
end

function ItemGrid:_validateStackIsSearched(stack, playerNum)
    if not self:isUnsearched(playerNum) then
        return true
    end

    local frontItem = ItemStack.getFrontItem(stack, self.inventory)
    local frontItemID = frontItem and frontItem:getID() or nil
    if not frontItemID then
        return false
    end

    local session = ItemGrid._getSearchSession(playerNum, self)
    return session and session.searchedStackIDs[frontItemID]
end


-- Grid Persistence Logic

function ItemGrid:resetGridData()
    self:_getSavedContainerData()[self.gridIndex] = {}
    self:refresh()
end

function ItemGrid:deleteGridData()
    self:_getSavedContainerData()[self.gridIndex] = nil
end

function ItemGrid:_getSavedGridData()
    local containerData, parent = self:_getSavedContainerData()

    if not containerData[self.gridIndex] then
        containerData[self.gridIndex] = { stacks = {} }
    end

    return containerData[self.gridIndex], parent
end

function ItemGrid:_getSavedContainerData()
    local modData, parent = self:_getParentModData()
    if not modData.gridContainers then
        modData.gridContainers = {}
    end

    local invType = self.secondaryTarget and self.secondaryTarget:getID() or self.containerDefinition.trueType or self.inventory:getType()
    if not modData.gridContainers[invType] then
        modData.gridContainers[invType] = { stacks = {} }
    end

    return modData.gridContainers[invType], parent
end

function ItemGrid:_getParentModData()
    if self.isPlayerInventory then
        local player = self.inventory:getParent()
        return player:getModData(), player
    end

    if self.isFloor then
        return self._floorModData, nil
    end

    if self.isProxInv then
        return self._proxData, nil
    end

    local itemContainer = self.inventory:getContainingItem()
    if itemContainer then
        return TetrisClient.getInventoryContainerModData(itemContainer)
    end

    local isoObject = self.inventory:getParent()
    if isoObject then
        if instanceof(isoObject, "BaseVehicle") then
            return TetrisClient.getVehicleModData(isoObject)
        end

        -- Corpses are IsoDeadBody entries in the square's static-moving-object
        -- list, not ordinary IsoObjects.  B42.20 gives them a dedicated stable
        -- packet type.  Sending them through the generic world-container key
        -- made every corpse with the same square/sprite collide, leaving the
        -- grid blank until a transfer forced new placement metadata.
        if instanceof(isoObject, "IsoDeadBody") then
            return isoObject:getModData(), isoObject
        end

        return TetrisClient.getWorldContainerModData(isoObject, self.inventory)
    end

    --print("Error: ItemGrid:_getParentModData() An invalid container setup was found. Data will not be saved.")
    return {} -- Return an empty table so we don't error out
end

local TETRIS_UUID = "TetrisUUID"
function ItemGrid._getPlayerUUID(playerNum)
    local player = getSpecificPlayer(playerNum)

    local uuid = player:getModData()[TETRIS_UUID]
    if not uuid then
        uuid = getRandomUUID()
        player:getModData()[TETRIS_UUID] = uuid
        TetrisClient.queueModDataSync(player)
    end

    return uuid
end

function ItemGrid:_sendModData()
    if isClient() then
        local _, parent = self:_getParentModData()
        if parent then
            -- MP FIX (grid wipe): any deliberate removals recorded on this grid
            -- since the last transmit ride along with the next sync, so the
            -- server can honor them as intentional instead of treating the
            -- write as a stale/partial clobber of other players' data.
            -- Do not use Lua's global next() here.  It is absent in some B42.20
            -- Kahlua client environments and aborts initial UI construction with
            -- "Object tried to call nil in _sendModData".  pairs() is exported
            -- consistently and lets us perform the same non-empty test safely.
            if self._tetrisDroppedStacks then
                local hasDroppedStacks = false
                for _ in pairs(self._tetrisDroppedStacks) do
                    hasDroppedStacks = true
                    break
                end
                if hasDroppedStacks then
                    TetrisClient.flagDroppedStacks(parent, self._tetrisDroppedStacks)
                end
            end
            TetrisClient.queueModDataSync(parent)
        end
    end
end

return ItemGrid
