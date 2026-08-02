require("ISUI/ISInventoryPaneContextMenu")
require("TimedActions/ISBaseTimedAction")
require("TimedActions/ISTimedActionQueue")
pcall(require, "TimedActions/ISInventoryTransferAction")
pcall(require, "TimedActions/ISLoadBulletsInMagazine")
pcall(require, "TimedActions/ISUnloadBulletsFromMagazine")

local Compat = {}

Compat.DEBUG = false
Compat.ENABLE_MAGSTORAGE_DEBUG = false
Compat.ENABLE_EXTRA_CLEANUP = false
Compat.CLEANUP_REASON_LOAD = "load all magazines"
Compat.CLEANUP_REASON_UNLOAD = "unload all magazines"
Compat._sessionSeq = 0
Compat._activeQueueSession = nil
Compat._sessions = {}

local queueFinalCleanup

local function debugLog(...)
    if not Compat.DEBUG then
        return
    end

    local msg = "[INVENTORY_TETRISP] LoadAllMagsCompat:"
    for i = 1, select("#", ...) do
        msg = msg .. " " .. tostring(select(i, ...))
    end
    print(msg)
end

local function safeCall(fn, fallback)
    local ok, result = pcall(fn)
    if ok then
        return result
    end
    return fallback
end


local function unpackTable(args)
    if table.unpack then
        return table.unpack(args)
    end
    return unpack(args)
end

local function getFullType(item)
    if not item then return nil end
    return safeCall(function() return item:getFullType() end, nil)
end

local function getType(item)
    if not item then return nil end
    return safeCall(function() return item:getType() end, nil)
end

local function getItemId(item)
    if not item or not item.getID then return nil end
    return safeCall(function() return item:getID() end, nil)
end

local function getItemName(item)
    if not item then return "nil" end
    return tostring(getFullType(item) or getType(item) or "unknown") .. "#" .. tostring(getItemId(item) or "?")
end

local function getContainerItem(container)
    if not container then return nil end
    return safeCall(function() return container:getContainingItem() end, nil)
end

local function getContainerName(container)
    if not container then return "nil" end

    local item = getContainerItem(container)
    if item then
        return tostring(getFullType(item) or getType(item) or "containerItem") .. ":" .. tostring(safeCall(function() return item:getName() end, "?"))
    end

    return tostring(safeCall(function() return container:getType() end, "container"))
end

local function getItemContainerName(item)
    if not item then return "nil" end
    return getContainerName(safeCall(function() return item:getContainer() end, nil))
end

local function getMagStorage()
    local magStorage = safeCall(function()
        return require("InventoryTetris/Patches/Core/ZZ_InventoryTetris_MagStorage")
    end, nil)

    if magStorage and type(magStorage.queueReturn) == "function" then
        return magStorage
    end

    if _G.InventoryTetrisMagStorage and type(_G.InventoryTetrisMagStorage.queueReturn) == "function" then
        return _G.InventoryTetrisMagStorage
    end

    if _G.MagStorage and type(_G.MagStorage.queueReturn) == "function" then
        return _G.MagStorage
    end

    return nil
end

local function isAssignedMagStorageContainer(container)
    local magStorage = getMagStorage()
    if not magStorage or type(magStorage.isAssignedContainer) ~= "function" then
        return false
    end

    return safeCall(function()
        return magStorage.isAssignedContainer(container)
    end, false) == true
end

local function setPreferredReturn(item, container, reason)
    if not item or not container or not isAssignedMagStorageContainer(container) then
        return false
    end

    local magStorage = getMagStorage()
    if not magStorage or type(magStorage.setPreferredReturnContainer) ~= "function" then
        return false
    end

    local ok = magStorage.setPreferredReturnContainer(item, container, reason)
    if ok then
        debugLog("preferred return set", getItemName(item), "container=" .. getContainerName(container), "reason=" .. tostring(reason))
    end
    return ok == true
end

local function getPreferredReturn(item)
    local magStorage = getMagStorage()
    if not magStorage or type(magStorage.getPreferredReturnContainer) ~= "function" then
        return nil
    end

    return magStorage.getPreferredReturnContainer(item)
end

local function queueMagStorageReturn(playerObj, item, reason)
    local magStorage = getMagStorage()
    if not magStorage or type(magStorage.queueReturn) ~= "function" then
        debugLog("queue return skipped; MagStorage missing", getItemName(item), tostring(reason))
        return false
    end

    local ok = magStorage.queueReturn(playerObj, item, reason)
    debugLog("queue return", tostring(reason), getItemName(item), "ok=" .. tostring(ok), "container=" .. getItemContainerName(item))
    return ok == true
end

local function returnCleanupItem(playerObj, item, session, reason)
    local magStorage = getMagStorage()
    if not magStorage then
        debugLog("cleanup return skipped; MagStorage missing", getItemName(item), tostring(reason))
        return false, "missing"
    end

    local isLooseSessionAmmo = session and session.ammoFullType and getFullType(item) == session.ammoFullType
    local isSessionMagazine = session and session.magazineType and getType(item) == session.magazineType

    -- Final Load All cleanup must not leave magazine returns as queued timed transfers.
    -- At high game speed / high UI lag those queued transfers can remain pending or be
    -- cleared later, which is why the last empty mag could stay in main inventory.
    if (isLooseSessionAmmo or isSessionMagazine) and type(magStorage.directReturnNow) == "function" then
        local ok = magStorage.directReturnNow(playerObj, item, reason)
        debugLog("direct cleanup return", tostring(reason), getItemName(item), "kind=" .. (isSessionMagazine and "mag" or "ammo"), "ok=" .. tostring(ok), "container=" .. getItemContainerName(item))
        if ok == true then
            return true, "direct"
        end
        debugLog("direct cleanup fallback queue", tostring(reason), getItemName(item), "kind=" .. (isSessionMagazine and "mag" or "ammo"))
    end

    if type(magStorage.queueReturn) == "function" then
        local ok = magStorage.queueReturn(playerObj, item, reason)
        debugLog("queue cleanup return", tostring(reason), getItemName(item), "ok=" .. tostring(ok), "container=" .. getItemContainerName(item))
        return ok == true, "queued"
    end

    return false, "no queueReturn"
end

local function getAmmoFullTypeFromMagazine(magazine)
    return safeCall(function()
        local ammoType = magazine and magazine:getAmmoType()
        if type(ammoType) == "string" then
            return ammoType
        end
        return ammoType and ammoType:getItemKey() or nil
    end, nil)
end

local function getMagazineCleanupData(magazine)
    if not magazine then
        return nil, nil
    end

    return getType(magazine), getAmmoFullTypeFromMagazine(magazine)
end

local function itemMatchesSession(item, session)
    if not item or not session then
        return false
    end

    local itemType = getType(item)
    local fullType = getFullType(item)

    return (session.magazineType and itemType == session.magazineType)
        or (session.ammoFullType and fullType == session.ammoFullType)
end

local function countMatchingItemsInRoot(playerObj, session)
    local inventory = safeCall(function() return playerObj:getInventory() end, nil)
    if not inventory or not session then
        return 0, 0
    end

    local magCount = 0
    local ammoCount = 0
    local items = safeCall(function() return inventory:getItems() end, nil)
    local size = tonumber(safeCall(function() return items:size() end, 0)) or 0

    for i = 0, size - 1 do
        local item = safeCall(function() return items:get(i) end, nil)
        if item then
            if session.magazineType and getType(item) == session.magazineType then
                magCount = magCount + 1
            elseif session.ammoFullType and getFullType(item) == session.ammoFullType then
                ammoCount = ammoCount + 1
            end
        end
    end

    return magCount, ammoCount
end

local function countMatchingItemsRecurse(playerObj, session)
    local inventory = safeCall(function() return playerObj:getInventory() end, nil)
    if not inventory or not session then
        return 0, 0
    end

    local magCount = 0
    local ammoCount = 0

    if session.magazineType then
        magCount = tonumber(safeCall(function() return inventory:getItemCountRecurse(session.magazineType) end, 0)) or 0
    end

    if session.ammoFullType then
        ammoCount = tonumber(safeCall(function() return inventory:getItemCountRecurse(session.ammoFullType) end, 0)) or 0
    end

    return magCount, ammoCount
end

local function makeSession(mode, playerObj, magazine)
    Compat._sessionSeq = Compat._sessionSeq + 1

    local magazineType, ammoFullType = getMagazineCleanupData(magazine)
    local session = {
        id = Compat._sessionSeq,
        mode = mode,
        playerObj = playerObj,
        selectedMagazineId = getItemId(magazine),
        selectedMagazineName = getItemName(magazine),
        magazineType = magazineType,
        ammoFullType = ammoFullType,
        actionSeq = 0,
        transferSeq = 0,
        taggedActions = 0,
        taggedTransfers = 0,
    }

    local rootMags, rootAmmo = countMatchingItemsInRoot(playerObj, session)
    local allMags, allAmmo = countMatchingItemsRecurse(playerObj, session)

    debugLog(
        "session#" .. tostring(session.id),
        mode,
        "begin",
        "selected=" .. tostring(session.selectedMagazineName),
        "magazineType=" .. tostring(magazineType),
        "ammoFullType=" .. tostring(ammoFullType),
        "rootMags=" .. tostring(rootMags),
        "rootAmmo=" .. tostring(rootAmmo),
        "allMags=" .. tostring(allMags),
        "allAmmo=" .. tostring(allAmmo)
    )

    Compat._sessions[session.id] = session
    return session
end

local function describeMagazine(magazine)
    if not magazine then
        return "mag=nil"
    end

    return "mag=" .. getItemName(magazine)
        .. " container=" .. getItemContainerName(magazine)
        .. " ammo=" .. tostring(safeCall(function() return magazine:getCurrentAmmoCount() end, "?"))
        .. "/" .. tostring(safeCall(function() return magazine:getMaxAmmo() end, "?"))
end

local function tagAction(action, session, mode, magazine, extra)
    if not action or not session or not magazine then
        return action
    end

    if session.magazineType and getType(magazine) ~= session.magazineType then
        return action
    end

    session.actionSeq = session.actionSeq + 1
    session.taggedActions = session.taggedActions + 1

    action._itLoadAllMagsCompat = {
        session = session,
        mode = mode,
        actionId = session.actionSeq,
        magazineId = getItemId(magazine),
        beforeAmmo = safeCall(function() return magazine:getCurrentAmmoCount() end, nil),
    }

    local preferred = getPreferredReturn(magazine)
    local currentContainer = safeCall(function() return magazine:getContainer() end, nil)
    if not preferred and isAssignedMagStorageContainer(currentContainer) then
        preferred = currentContainer
        setPreferredReturn(magazine, currentContainer, tostring(mode) .. " magazine source")
    end
    if preferred then
        action._tetrisMagStoragePreferredContainer = preferred
        debugLog("action preferred", "session#" .. tostring(session.id), "action#" .. tostring(session.actionSeq), getItemName(magazine), "container=" .. getContainerName(preferred))
    end

    debugLog(
        "session#" .. tostring(session.id),
        "action#" .. tostring(session.actionSeq),
        "tag",
        mode,
        describeMagazine(magazine),
        extra or ""
    )

    return action
end

local function tagTransferAction(action, session, item, srcContainer, destContainer)
    if not action or not session or not itemMatchesSession(item, session) then
        return action
    end

    session.transferSeq = session.transferSeq + 1
    session.taggedTransfers = session.taggedTransfers + 1

    action._itLoadAllMagsCompatTransfer = {
        session = session,
        transferId = session.transferSeq,
        itemId = getItemId(item),
        itemName = getItemName(item),
    }

    setPreferredReturn(item, srcContainer, tostring(session.mode) .. " transfer source")

    debugLog(
        "session#" .. tostring(session.id),
        "transfer#" .. tostring(session.transferSeq),
        "tag",
        getItemName(item),
        "from=" .. getContainerName(srcContainer),
        "to=" .. getContainerName(destContainer)
    )

    return action
end

local function logTaggedActionPoint(action, point)
    local tag = action and action._itLoadAllMagsCompat
    if not tag then
        return
    end

    local mag = action.magazine
    debugLog(
        "session#" .. tostring(tag.session.id),
        "action#" .. tostring(tag.actionId),
        point,
        tag.mode,
        describeMagazine(mag),
        "tagBeforeAmmo=" .. tostring(tag.beforeAmmo)
    )

    if point == "perform-after"
        and tag.session
        and tag.actionId == tag.session.taggedActions
        and queueFinalCleanup
    then
        queueFinalCleanup(tag.session)
    end
end

local function finishSession(session)
    if not session then
        return
    end

    local rootMags, rootAmmo = countMatchingItemsInRoot(session.playerObj, session)
    local allMags, allAmmo = countMatchingItemsRecurse(session.playerObj, session)

    debugLog(
        "session#" .. tostring(session.id),
        session.mode,
        "queue finished",
        "taggedActions=" .. tostring(session.taggedActions),
        "taggedTransfers=" .. tostring(session.taggedTransfers),
        "rootMags=" .. tostring(rootMags),
        "rootAmmo=" .. tostring(rootAmmo),
        "allMags=" .. tostring(allMags),
        "allAmmo=" .. tostring(allAmmo),
        "extraCleanup=" .. tostring(Compat.ENABLE_EXTRA_CLEANUP)
    )
end

local FinalCleanupAction = ISBaseTimedAction:derive("LoadAllMagsFinalCleanupAction")

function FinalCleanupAction:isValid()
    return self.character ~= nil and not self.character:isDead()
end

function FinalCleanupAction:start()
    self.maxTime = 0
    if self.action and self.action.setTime then
        safeCall(function() self.action:setTime(0) end, nil)
    end
end

local function scanRootForFinalCleanup(playerObj, session)
    local inventory = safeCall(function() return playerObj:getInventory() end, nil)
    if not inventory or not session then
        return 0
    end

    local items = safeCall(function() return inventory:getItems() end, nil)
    local size = tonumber(safeCall(function() return items:size() end, 0)) or 0
    local queued = 0

    local snapshot = {}
    for i = 0, size - 1 do
        local item = safeCall(function() return items:get(i) end, nil)
        if item and itemMatchesSession(item, session) and safeCall(function() return item:getContainer() end, nil) == inventory then
            table.insert(snapshot, item)
        end
    end

    local direct = 0
    for _, item in ipairs(snapshot) do
        local ok, mode = returnCleanupItem(playerObj, item, session, session.mode .. " final cleanup")
        if ok then
            if mode == "direct" then
                direct = direct + 1
            else
                queued = queued + 1
            end
        end
    end

    session._lastFinalDirect = direct
    return queued
end

function FinalCleanupAction:perform()
    local queued = scanRootForFinalCleanup(self.character, self.session)
    debugLog(
        "session#" .. tostring(self.session and self.session.id),
        "final cleanup",
        "mode=" .. tostring(self.session and self.session.mode),
        "queued=" .. tostring(queued),
        "direct=" .. tostring(self.session and self.session._lastFinalDirect or 0)
    )
    ISBaseTimedAction.perform(self)
end

function FinalCleanupAction:new(character, session)
    local o = ISBaseTimedAction.new(self, character)
    o.session = session
    o.maxTime = 0
    o.stopOnWalk = false
    o.stopOnRun = false
    return o
end

queueFinalCleanup = function(session)
    if not session or session.cleanupQueued then
        return false
    end

    session.cleanupQueued = true
    ISTimedActionQueue.add(FinalCleanupAction:new(session.playerObj, session))
    debugLog("session#" .. tostring(session.id), "final cleanup queued", "mode=" .. tostring(session.mode))
    return true
end

local function installActionWrappers()
    local wrappedAny = false

    if not Compat._loadActionWrapped and ISLoadBulletsInMagazine and type(ISLoadBulletsInMagazine.new) == "function" then
        local oldLoadNew = ISLoadBulletsInMagazine.new
        function ISLoadBulletsInMagazine:new(character, magazine, ammoCount, ...)
            local action = oldLoadNew(self, character, magazine, ammoCount, ...)
            return tagAction(action, Compat._activeQueueSession, "load", magazine, "ammoCount=" .. tostring(ammoCount))
        end

        if type(ISLoadBulletsInMagazine.perform) == "function" then
            local oldLoadPerform = ISLoadBulletsInMagazine.perform
            function ISLoadBulletsInMagazine:perform(...)
                local result = oldLoadPerform(self, ...)
                logTaggedActionPoint(self, "perform-after")
                return result
            end
        end

        Compat._loadActionWrapped = true
        wrappedAny = true
        debugLog("wrapped ISLoadBulletsInMagazine")
    elseif not Compat._loadActionWrapped then
        debugLog("ISLoadBulletsInMagazine not available yet")
    end

    if not Compat._unloadActionWrapped and ISUnloadBulletsFromMagazine and type(ISUnloadBulletsFromMagazine.new) == "function" then
        local oldUnloadNew = ISUnloadBulletsFromMagazine.new
        function ISUnloadBulletsFromMagazine:new(character, magazine, ...)
            local action = oldUnloadNew(self, character, magazine, ...)
            return tagAction(action, Compat._activeQueueSession, "unload", magazine, "")
        end

        if type(ISUnloadBulletsFromMagazine.perform) == "function" then
            local oldUnloadPerform = ISUnloadBulletsFromMagazine.perform
            function ISUnloadBulletsFromMagazine:perform(...)
                local result = oldUnloadPerform(self, ...)
                logTaggedActionPoint(self, "perform-after")
                return result
            end
        end

        Compat._unloadActionWrapped = true
        wrappedAny = true
        debugLog("wrapped ISUnloadBulletsFromMagazine")
    elseif not Compat._unloadActionWrapped then
        debugLog("ISUnloadBulletsFromMagazine not available yet")
    end

    if not Compat._transferActionWrapped and ISInventoryTransferAction and type(ISInventoryTransferAction.new) == "function" then
        local oldTransferNew = ISInventoryTransferAction.new
        function ISInventoryTransferAction:new(character, item, srcContainer, destContainer, ...)
            local action = oldTransferNew(self, character, item, srcContainer, destContainer, ...)
            return tagTransferAction(action, Compat._activeQueueSession, item, srcContainer, destContainer)
        end

        Compat._transferActionWrapped = true
        wrappedAny = true
        debugLog("wrapped ISInventoryTransferAction")
    elseif not Compat._transferActionWrapped then
        debugLog("ISInventoryTransferAction not available yet")
    end

    Compat._actionsWrapped = Compat._loadActionWrapped and Compat._unloadActionWrapped and Compat._transferActionWrapped
    return Compat._actionsWrapped or wrappedAny
end

local function installContextWrappers()
    if Compat._contextWrapped then
        return true
    end

    if not ISInventoryPaneContextMenu then
        return false
    end

    local loadAll = ISInventoryPaneContextMenu.onLoadBulletsInAllMagazines
    local unloadAll = ISInventoryPaneContextMenu.onUnloadBulletsFromAllMagazines

    if type(loadAll) ~= "function" and type(unloadAll) ~= "function" then
        debugLog("Load All magazine context functions not available yet")
        return false
    end

    if type(loadAll) == "function" then
        local oldLoadAll = loadAll
        ISInventoryPaneContextMenu.onLoadBulletsInAllMagazines = function(playerObj, magazine, ...)
            installActionWrappers()

            local session = makeSession("loadAll", playerObj, magazine)
            local args = { ... }
            Compat._activeQueueSession = session
            local ok, result = pcall(function()
                return oldLoadAll(playerObj, magazine, unpackTable(args))
            end)
            Compat._activeQueueSession = nil
            finishSession(session)

            if not ok then
                debugLog("session#" .. tostring(session.id), "loadAll ERROR", tostring(result))
                error(result)
            end
            return result
        end
        debugLog("wrapped onLoadBulletsInAllMagazines")
    end

    if type(unloadAll) == "function" then
        local oldUnloadAll = unloadAll
        ISInventoryPaneContextMenu.onUnloadBulletsFromAllMagazines = function(playerObj, magazine, ...)
            installActionWrappers()

            local session = makeSession("unloadAll", playerObj, magazine)
            local args = { ... }
            Compat._activeQueueSession = session
            local ok, result = pcall(function()
                return oldUnloadAll(playerObj, magazine, unpackTable(args))
            end)
            Compat._activeQueueSession = nil
            finishSession(session)

            if not ok then
                debugLog("session#" .. tostring(session.id), "unloadAll ERROR", tostring(result))
                error(result)
            end
            return result
        end
        debugLog("wrapped onUnloadBulletsFromAllMagazines")
    end

    Compat._contextWrapped = true
    return true
end

local function installAll()
    installActionWrappers()
    installContextWrappers()
end

Events.OnGameBoot.Add(installAll)
Events.OnGameStart.Add(installAll)

local retryTicks = 0
Events.OnTick.Add(function()
    if Compat._contextWrapped and Compat._actionsWrapped then
        return
    end

    retryTicks = retryTicks + 1
    if retryTicks > 600 then
        return
    end

    if retryTicks % 30 == 0 then
        installAll()
    end
end)

return Compat
