local DragAndDrop = require("InventoryTetris/System/DragAndDrop")
local DragItemRenderer = require("InventoryTetris/UI/TetrisDragItemRenderer")
local ControllerNode = require("InventoryTetris/UI/ControllerNode")

-- Injects the new control scheme into the InventoryPage class.
---@diagnostic disable: duplicate-set-field

local function safeSetVisible(uiElement, state)
	if not uiElement or not uiElement.setVisible then
		return
	end

	local ok, err = pcall(function()
		uiElement:setVisible(state == true)
	end)

	if not ok and not uiElement._tetrisSafeVisibleWarned then
		uiElement._tetrisSafeVisibleWarned = true
		print("[INVENTORY_TETRISP] WARNING: skipped setVisible on stale UI element: " .. tostring(err))
	end
end

Events.OnGameBoot.Add(function()

	function ISInventoryPage:tetrisGetSisterPage()
		local inv = getPlayerInventory(self.player)
		if inv ~= self then
			return inv
		end
		return getPlayerLoot(self.player)
	end

	local og_createChildren = ISInventoryPage.createChildren
	function ISInventoryPage:createChildren()
		og_createChildren(self)

		--- Button to replace the "LOOT ALL" and ""TRANSFER ALL" buttons when container needs to be searched.
		self.tetrisSearchButton = ISButton:new(3 + self:titleBarHeight() * 2 + 1, 0, 50, self:titleBarHeight(), getText("UI_tetris_buttons_search"), self, ISInventoryPage.tetrisSearchAll)
		self.tetrisSearchButton:initialise()
		self.tetrisSearchButton.borderColor.a = 0.0
		self.tetrisSearchButton.backgroundColor.a = 0.0
		self.tetrisSearchButton.backgroundColorMouseOver.a = 0.7
		safeSetVisible(self.tetrisSearchButton, false)
		self:addChild(self.tetrisSearchButton)

		if self.onCharacter then
			self.dragItemRenderer = DragItemRenderer:new(self.equipmentUiPanel, self.player)
			self.dragItemRenderer:initialise()
			self.dragItemRenderer:addToUIManager()
		end

		ControllerNode
			:injectControllerNode(self, true)
			:setChildrenNodeProvider(function()
				local children = {}

				if not self.inventoryPane or not self.inventoryPane.gridContainerUis then
					return children
				end

				for _, containerUi in ipairs(self.inventoryPane.gridContainerUis) do
					if containerUi and containerUi.controllerNode then
						table.insert(children, containerUi.controllerNode)
					end

					if containerUi
						and containerUi.overflowRenderer
						and containerUi.overflowRenderer.isEmpty
						and not containerUi.overflowRenderer:isEmpty()
						and containerUi.overflowRenderer.controllerNode
					then
						table.insert(children, containerUi.overflowRenderer.controllerNode)
					end
				end

				return children
			end)
			:setJoypadDownHandler(function(self, button)
				local playerInventory = getPlayerInventory(self.player)
				local lootInventory = getPlayerLoot(self.player)
				if button == Joypad.LBumper and self ~= playerInventory then
					setJoypadFocus(self.player, playerInventory)
					return true
				elseif button == Joypad.RBumper and self ~= lootInventory then
					setJoypadFocus(self.player, lootInventory)
					return true
				end

				-- Move to the next container input
				if self == playerInventory and button == Joypad.LBumper or self == lootInventory and button == Joypad.RBumper then
					-- Find the lowest container (support for ReorderContainers mod)
					local lastButton = self.selectedButton
					if lastButton and self.backpacks then
						for _, button in ipairs(self.backpacks) do
							if button and button:getY() > lastButton:getY() then
								lastButton = button
							end
						end
					end

					if lastButton == self.selectedButton
						and self.inventoryPane
						and self.inventoryPane.tetrisWindowManager
						and self.inventoryPane.tetrisWindowManager:hasOpenWindows()
					then
						self.inventoryPane.tetrisWindowManager:focusFirstWindow()
					end
				end

				return false
			end)

		-- Ensure needSearch is always a boolean before any prerender/updateLootButtonsForTetrisSearch call.
		self.needSearch = false
	end

	function ISInventoryPage:tetrisSearchAll()
		if not self.inventoryPane or not self.inventoryPane.gridContainerUis then
			return
		end

		for _, containerUi in ipairs(self.inventoryPane.gridContainerUis) do
			if containerUi and containerUi.containerGrid and containerUi.containerGrid.searchAll then
				containerUi.containerGrid:searchAll()
			end
		end
	end

	function ISInventoryPage:checkTetrisSearch()
		self.needSearch = false

		if not self.inventoryPane or not self.inventoryPane.gridContainerUis then
			return
		end

		if not SandboxVars
			or not SandboxVars.InventoryTetris
			or not SandboxVars.InventoryTetris.EnableSearch
		then
			return
		end

		for _, containerUi in ipairs(self.inventoryPane.gridContainerUis) do
			local isLootOrSelected = not self.onCharacter or containerUi.inventory == self.inventoryPane.inventory
			if isLootOrSelected and containerUi.containerGrid and containerUi.containerGrid.areAnyUnsearched then
				self.needSearch = containerUi.containerGrid:areAnyUnsearched() == true
				if self.needSearch then
					return
				end
			end
		end
	end

	function ISInventoryPage:updateLootButtonsForTetrisSearch()
		local sisterPage = self:tetrisGetSisterPage()
		local selfNeedSearch = self.needSearch == true
		local sisterNeedSearch = sisterPage and (sisterPage.needSearch == true)
		local needsSearch = selfNeedSearch or sisterNeedSearch

		if self.onCharacter then
			-- transferAll button is currently disabled in base game
			-- self.transferAll:setVisible(not needsSearch)
			-- self.tetrisSearchButton:setX(self.transferAll:getX())

			-- Support for "Easy Drop n' Loot"
			safeSetVisible(self.EDNLDropItems, not needsSearch)
		else
			-- removeAll button is currently disabled in base game
			-- self.lootAll:setVisible(not needsSearch)
			-- self.removeAll:setVisible(not needsSearch and self:isRemoveButtonVisible())

			-- Support for "Easy Drop n' Loot"
			safeSetVisible(self.EDNLLootItems, not needsSearch)
		end

		safeSetVisible(self.tetrisSearchButton, needsSearch and selfNeedSearch)
	end

	local og_prerender = ISInventoryPage.prerender
	function ISInventoryPage:prerender()
		og_prerender(self)
		self:updateLootButtonsForTetrisSearch()
	end

	local og_refreshBackpacks = ISInventoryPage.refreshBackpacks
	function ISInventoryPage:refreshBackpacks()
		og_refreshBackpacks(self)

		if self.inventoryPane and self.inventoryPane.tetrisWindowManager then
			self.inventoryPane.tetrisWindowManager:closeIfInvalid(self)
		end

		if self.controllerNode and self.controllerNode.isFocused then
			self.controllerNode:refreshSelectedChild()
		end
	end

	local og_update = ISInventoryPage.update
	function ISInventoryPage:update()
		og_update(self)

		if DragAndDrop.getDraggedStack() then
			self.collapseCounter = 0
			if isClient() and self.isCollapsed and self.inventoryPane and self.inventoryPane.inventory then
				self.inventoryPane.inventory:requestSync()
			end
			self.isCollapsed = false
			self:clearMaxDrawHeight()
			self.collapseCounter = 0
		end
	end

	local og_bringToTop = ISInventoryPage.bringToTop
	function ISInventoryPage:bringToTop()
		og_bringToTop(self)

		if self.inventoryPane and self.inventoryPane.tetrisWindowManager then
			self.inventoryPane.tetrisWindowManager:keepChildWindowsOnTop()
		end
	end

	local og_setVisible = ISInventoryPage.setVisible
	function ISInventoryPage:setVisible(state)
		og_setVisible(self, state)

		if not state and self.inventoryPane and self.inventoryPane.tetrisWindowManager then
			self.inventoryPane.tetrisWindowManager:closeAll()
		end
	end

	local og_onRightMouseDownOutside = ISInventoryPage.onRightMouseDownOutside
	function ISInventoryPage:onRightMouseDownOutside(x, y)
		og_onRightMouseDownOutside(self, x, y)

		local sisterPage = self:tetrisGetSisterPage()
		if sisterPage and sisterPage:isMouseOver() then
			self.isCollapsed = false
			self:clearMaxDrawHeight()
		end
	end

	local og_onMouseDownOutside = ISInventoryPage.onMouseDownOutside
	function ISInventoryPage:onMouseDownOutside(x, y)
		og_onMouseDownOutside(self, x, y)

		local sisterPage = self:tetrisGetSisterPage()
		if sisterPage and sisterPage:isMouseOver() then
			self.isCollapsed = false
			self:clearMaxDrawHeight()
		end
	end

	local og_onKeyPressed = ISInventoryPage.onKeyPressed
	function ISInventoryPage.onKeyPressed(key)
		local closeKey = getCore():getKey("tetris_close_window")
		if key == closeKey then
			local playerInventory = getPlayerInventory(0)
			if playerInventory
				and playerInventory.inventoryPane
				and playerInventory.inventoryPane.tetrisWindowManager
			then
				local closedAWindow = playerInventory.inventoryPane.tetrisWindowManager:closeTopWindow()
				if closedAWindow and closeKey == getCore():getKey("Toggle Inventory") then
					return
				end
			end
		end

		og_onKeyPressed(key)
	end

	local og_selectNextContainer = ISInventoryPage.selectNextContainer
	function ISInventoryPage:selectNextContainer()
		og_selectNextContainer(self)

		if self.controllerNode and self.controllerNode.isFocused then
			self.controllerNode:refreshSelectedChild()
		end
	end

	local og_selectContainer = ISInventoryPage.selectContainer
	function ISInventoryPage:selectContainer(button)
		og_selectContainer(self, button)

		if button and button.inventory and self.inventoryPane and self.inventoryPane.scrollToContainer then
			self.inventoryPane:scrollToContainer(button.inventory)
		end

		-- Move cursor to the selected container when using a controller.
		if self.joyfocus and self.inventoryPane and self.inventoryPane.gridContainerUis then
			for _, containerUi in ipairs(self.inventoryPane.gridContainerUis) do
				if containerUi.inventory == button.inventory then
					self.controllerNode:setSelectedChild(containerUi.controllerNode)
					return
				end
			end
		end
	end

	Events.OnKeyPressed.Remove(og_onKeyPressed)
	Events.OnKeyPressed.Add(ISInventoryPage.onKeyPressed)
end)