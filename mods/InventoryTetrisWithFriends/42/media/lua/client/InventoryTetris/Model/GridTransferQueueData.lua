-- Parses the player's action queue into data that summarizes item transfer information for use in renderering.
-- Allows us to show previews of in-progress and upcoming item transfers.
--
-- StackAll / ISConsolidateDrainable support:
-- Inventory Tetris normally only tracks ISInventoryTransferAction here. StackAll
-- uses ISConsolidateDrainable, so the visible grid stack can keep drawing an
-- arbitrary cached "front" thread while a different thread is being drained or
-- filled.  This file now records consolidate source/target items so the renderer
-- can draw the active drainable item for that stack.

local GridTransferQueueData = {}

function GridTransferQueueData.build(playerNum)
    local data = {}
    setmetatable(data, { __index = GridTransferQueueData })

    data.incoming = {}
    data.outgoing = {}
    data.consolidate = {}
    data.activeConsolidate = {}

    local player = getSpecificPlayer(playerNum)
    local queueObj = ISTimedActionQueue.getTimedActionQueue(player)

    for _, action in ipairs(queueObj.queue) do
        data:processAction(action, false)
    end

    if queueObj.current then
        data:processAction(queueObj.current, true)
    end

    return data
end

local function isConsolidateAction(action)
    if not action then
        return false
    end

    if action.Type == "ISConsolidateDrainable" then
        return true
    end

    -- Some actions do not expose Type consistently depending on load order.
    -- Vanilla consolidate actions have these fields after new().
    return action.drainable ~= nil
        and action.intoItem ~= nil
        and action.fromStart ~= nil
        and action.intoStart ~= nil
end

function GridTransferQueueData:_ensureOutgoing(container)
    if not self.outgoing[container] then
        self.outgoing[container] = {}
    end
    return self.outgoing[container]
end

function GridTransferQueueData:_ensureConsolidate(container)
    if not self.consolidate[container] then
        self.consolidate[container] = {}
    end
    return self.consolidate[container]
end

function GridTransferQueueData:_ensureActiveConsolidate(container)
    if not self.activeConsolidate[container] then
        self.activeConsolidate[container] = {}
    end
    return self.activeConsolidate[container]
end

function GridTransferQueueData:addConsolidateItem(item, action, role, isCurrent)
    if not item then
        return
    end

    local container = item:getContainer()
    if not container then
        return
    end

    -- This makes normal grid rendering know the item is involved in a queued
    -- action, the same way transfer actions are dimmed.
    self:_ensureOutgoing(container)[item] = action

    local info = {
        action = action,
        role = role,
        item = item,
        isCurrent = isCurrent and true or false,
    }

    self:_ensureConsolidate(container)[item] = info

    if isCurrent then
        self:_ensureActiveConsolidate(container)[item] = info
    end
end

function GridTransferQueueData:processConsolidateAction(action, isCurrent)
    self:addConsolidateItem(action.drainable, action, "source", isCurrent)
    self:addConsolidateItem(action.intoItem, action, "target", isCurrent)

    if action.otherItems then
        for _, item in ipairs(action.otherItems) do
            self:addConsolidateItem(item, action, "queued", false)
        end
    end
end

function GridTransferQueueData:processAction(action, isCurrent)
    if isConsolidateAction(action) then
        self:processConsolidateAction(action, isCurrent)
        return
    end

    if action.Type == "ISInventoryTransferAction" then
        local item = action.item
        local targetInv = action.destContainer
        local sourceInv = action.srcContainer

        if not targetInv or not sourceInv then
            return
        end

        if not self.outgoing[sourceInv] then
            self.outgoing[sourceInv] = {}
        end
        self.outgoing[sourceInv][item] = action

        local tetrisAware = action.gridIndex
        local gridKey = (action.gridIndex or "") .. (action.tetrisSecondary and tostring(action.tetrisSecondary) or "")
        if tetrisAware then
            if not self.incoming[targetInv] then
                self.incoming[targetInv] = {}
            end
            if not self.incoming[targetInv][gridKey] then
                self.incoming[targetInv][gridKey] = {}
            end
            self.incoming[targetInv][gridKey][item] = action
        end

        if action.queueList and #action.queueList > 0 then
            for _, queueData in ipairs(action.queueList) do
                for _, item in ipairs(queueData.items) do
                    self.outgoing[sourceInv][item] = action
                    if tetrisAware then
                        self.incoming[targetInv][gridKey][item] = action
                    end
                end
            end
        end
    end
end

function GridTransferQueueData:getOutgoingActions(container)
    return self.outgoing[container] and self.outgoing[container] or {}
end

function GridTransferQueueData:getIncomingActions(container, gridKey)
    return self.incoming[container] and self.incoming[container][gridKey] or {}
end

function GridTransferQueueData:getConsolidateActions(container)
    return self.consolidate[container] and self.consolidate[container] or {}
end

function GridTransferQueueData:getActiveConsolidateActions(container)
    return self.activeConsolidate[container] and self.activeConsolidate[container] or {}
end

-- Returns the active consolidate item that should visually represent a grid stack.
-- If both source and target are inside the same visible stack, prefer the target
-- because it shows the "new/full thread filling up".  If only the source is in
-- the stack, show the source draining.
function GridTransferQueueData:getActiveConsolidateItemForStack(container, stack)
    if not container or not stack or not stack.itemIDs then
        return nil
    end

    local active = self:getActiveConsolidateActions(container)
    if not active then
        return nil
    end

    local sourceInfo = nil
    local targetInfo = nil

    for itemID, _ in pairs(stack.itemIDs) do
        local item = container:getItemWithID(itemID)
        if item then
            local info = active[item]
            if info then
                if info.role == "target" then
                    targetInfo = info
                elseif info.role == "source" then
                    sourceInfo = info
                end
            end
        end
    end

    return targetInfo or sourceInfo
end

return GridTransferQueueData
