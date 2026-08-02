local ItemGridUI = require("InventoryTetris/UI/Grid/ItemGridUI_events")
local TetrisContainerData = require("InventoryTetris/Data/TetrisContainerData")
local TetrisValidation = require("InventoryTetris/Data/TetrisValidation")
local ItemStack = require("InventoryTetris/Model/ItemStack")

require("TimedActions/ISInventoryTransferAction")

local DEBUG_SAFE_GRID_TRANSFER = false

local function debugLog(...)
	if not DEBUG_SAFE_GRID_TRANSFER then
		return
	end

	local msg = "[INVENTORY_TETRISP] DEBUG SafeGridTransfer:"
	for i = 1, select("#", ...) do
		msg = msg .. " " .. tostring(select(i, ...))
	end
	print(msg)
end

local function warnLog(...)
	local msg = "[INVENTORY_TETRISP] WARNING SafeGridTransfer:"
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

local function getContainedInventory(item)
	if not item or not item.IsInventoryContainer or not item:IsInventoryContainer() then
		return nil
	end

	if item.getInventory then
		local ok, inv = pcall(function()
			return item:getInventory()
		end)

		if ok and inv then
			return inv
		end
	end

	if item.getItemContainer then
		local ok, inv = pcall(function()
			return item:getItemContainer()
		end)

		if ok and inv then
			return inv
		end
	end

	return nil
end

local function isSelfContainerTransfer(item, destContainer)
	local containedInventory = getContainedInventory(item)
	return containedInventory ~= nil and containedInventory == destContainer
end

local function isRealDraggedItem(item)
	return item ~= nil
		and item.getContainer ~= nil
		and item:getContainer() ~= nil
end

local function forEachRealItemInVanillaStack(vanillaStack, callback)
	if not vanillaStack or not vanillaStack.items then
		return 0
	end

	local count = 0
	local seen = {}

	-- MP FIX: stacks reach this function in two different shapes.
	--
	--   Tetris-built (ItemStack._createVanillaStackFromItems): index 1 is a
	--     deliberate duplicate of the front item, real contents are 1..n again.
	--   Vanilla-built (corpses, world containers, the vanilla loot pane):
	--     index 1 is a REAL item with no duplicate.
	--
	-- The old code guessed the shape from the length and skipped index 1
	-- whenever the stack had 2+ entries, which silently discarded a real item
	-- from every vanilla-built stack. That is the "some items move, some don't"
	-- bug when looting bodies and crates.
	--
	-- The `seen` set below already collapses the Tetris duplicate by item ID, so
	-- starting at 1 is correct for both shapes and the guess is unnecessary.
	for i = 1, #vanillaStack.items do
		local item = vanillaStack.items[i]
		if isRealDraggedItem(item) then
			local key = item.getID and item:getID() or item
			if not seen[key] then
				seen[key] = true
				count = count + 1
				callback(item, i)
			end
		end
	end

	return count
end

local function canBasicTransfer(playerObj, item, destContainer)
	if not playerObj then
		return false, "no player"
	end

	if not item then
		return false, "no item"
	end

	if not destContainer then
		return false, "no destination"
	end

	local srcContainer = item:getContainer()
	if not srcContainer then
		return false, "no source"
	end

	if srcContainer == destContainer then
		return false, "same source/destination"
	end

	if isSelfContainerTransfer(item, destContainer) then
		return false, "cannot put container inside itself"
	end

	if item:isFavorite() and not destContainer:isInCharacterInventory(playerObj) then
		return false, "favorite item cannot move out of character inventory"
	end

	if destContainer.isItemAllowed and not destContainer:isItemAllowed(item) then
		return false, "destination rejects item"
	end

	return true, "ok"
end

local function safeQueueTransfer(self, item, destContainer, target)
	local playerObj = getSpecificPlayer(self.playerNum)
	local canTransfer, reason = canBasicTransfer(playerObj, item, destContainer)

	if not canTransfer then
		debugLog("blocked", getItemName(item), reason)
		return false
	end

	if item:isEquipped()
		and not playerObj:isPrimaryHandItem(item)
		and not playerObj:isSecondaryHandItem(item)
	then
		self:unequipIfNeeded(playerObj, item)
	end

	local action = ISInventoryTransferAction:new(playerObj, item, item:getContainer(), destContainer)

	if target then
		action:setTetrisTarget(
			target.x,
			target.y,
			target.gridIndex,
			target.isRotated,
			target.secondaryTarget
		)
	elseif target == false then
		action.enforceTetrisRules = true
	end

	local okValid, valid = pcall(function()
		return action:isValid()
	end)

	if not okValid then
		warnLog("transfer validation errored; skipped", getItemName(item), tostring(valid))
		return false
	end

	if not valid then
		debugLog("transfer invalid; skipped", getItemName(item), "to", getContainerName(destContainer))
		return false
	end

	local okAdd, err = pcall(function()
		ISTimedActionQueue.add(action)
	end)

	if not okAdd then
		warnLog("failed to queue transfer; skipped", getItemName(item), tostring(err))
		return false
	end

	debugLog("queued", getItemName(item), "to", getContainerName(destContainer))
	return true
end

Events.OnGameBoot.Add(function()
	if ItemGridUI._roySafeGridTransferPatched then
		return
	end

	function ItemGridUI:handleDropOnContainer(vanillaStack, container)
		if not container then
			return
		end

		-- MP FIX: dropping onto a bag inside a crate/corpse used to `return` and
		-- eat the drop entirely. Transfer anyway, but without a client-authored
		-- tetris target so the server owns the placement (see the matching note
		-- in ItemGridUI_events.lua).
		local deferGridPlacement = false
		if isClient() then
			if container:getContainingItem() then
				if not self.grid.isOnPlayer and self.grid.containerDefinition.trueType ~= "floor" then
					deferGridPlacement = true
				end
			end
		end

		local frontItem = vanillaStack and vanillaStack.items and vanillaStack.items[1]
		if not frontItem then
			return
		end

		local containerDef = TetrisContainerData.getContainerDefinition(container)
		if not TetrisValidation.validateInsert(container, containerDef, frontItem) then
			return
		end

		-- nil  -> plain transfer, server decides placement
		-- false -> transfer with enforceTetrisRules
		-- Written out longhand because `x and nil or false` collapses to false.
		local transferTarget = false
		if deferGridPlacement then
			transferTarget = nil
		end

		forEachRealItemInVanillaStack(vanillaStack, function(item)
			safeQueueTransfer(self, item, container, transferTarget)
		end)
	end

	function ItemGridUI:handleDragAndDropTransfer(vanillaStack, gridX, gridY)
		local frontItem = vanillaStack and vanillaStack.items and vanillaStack.items[1]
		if not frontItem then
			return
		end

		if frontItem:IsInventoryContainer() and frontItem:getInventory() == self.grid.inventory then
			return
		end

		if not self.grid:doesItemFit(frontItem, gridX, gridY, self:_isDragItemRotated()) then
			return
		end

		if not TetrisValidation.validateInsert(self.grid.inventory, self.grid.containerDefinition, frontItem) then
			return
		end

		local target = {
			x = gridX,
			y = gridY,
			gridIndex = self.grid.gridIndex,
			isRotated = self:_isDragItemRotated(),
			secondaryTarget = self.grid.secondaryTarget,
		}

		forEachRealItemInVanillaStack(vanillaStack, function(item)
			safeQueueTransfer(self, item, self.grid.inventory, target)
		end)
	end

	function ItemGridUI:handleDropOnStackDifferentContainer(vanillaStack, targetStack)
		if not targetStack then
			return
		end

		local target = {
			x = targetStack.x,
			y = targetStack.y,
			gridIndex = self.grid.gridIndex,
			isRotated = targetStack.isRotated,
			secondaryTarget = self.grid.secondaryTarget,
		}

		forEachRealItemInVanillaStack(vanillaStack, function(item)
			safeQueueTransfer(self, item, self.grid.inventory, target)
		end)
	end

	ItemGridUI._roySafeGridTransferPatched = true
	print("[INVENTORY_TETRISP] SafeGridTransfer patch active")
end)