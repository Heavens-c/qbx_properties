local config = require 'config.server'
local sharedConfig = require 'config.shared'
local logger = require '@qbx_core.modules.logger'

-- =============================================================================
-- State Management
-- =============================================================================

enteredProperty = {}   -- [source] = propertyId
insideProperty = {}    -- [propertyId] = { source1, source2, ... }
citizenid = {}         -- [source] = citizenid (for disconnect handling)
local ring = {}              -- [propertyId] = { source1, source2, ... }
propertyCache = {}     -- [propertyId] = full property row (cached)
local coordsCache = {}       -- array of unique vec3 coords for client
local nextRoutingBucket = 1000 -- starting bucket for instanced properties

-- =============================================================================
-- Helpers
-- =============================================================================

--- Remove a player source from an array
---@param tbl table
---@param playerSource number
local function removeFromArray(tbl, playerSource)
    if not tbl then return end
    for i = #tbl, 1, -1 do
        if tbl[i] == playerSource then
            table.remove(tbl, i)
            return
        end
    end
end

--- Check if a citizen has access to a property (owner or keyholder)
---@param citizenId string
---@param propertyId number
---@return boolean
function hasAccess(citizenId, propertyId)
    local property = propertyCache[propertyId]
    if not property then
        property = MySQL.single.await('SELECT owner, keyholders FROM properties WHERE id = ?', {propertyId})
    end
    if not property then return false end

    if citizenId == property.owner then return true end

    local keyholders = type(property.keyholders) == 'string' and json.decode(property.keyholders) or property.keyholders
    if type(keyholders) ~= 'table' then return false end

    for i = 1, #keyholders do
        if citizenId == keyholders[i] then return true end
    end

    return false
end

--- Get a property from cache, falling back to DB
---@param propertyId number
---@return table|nil
function getProperty(propertyId)
    if propertyCache[propertyId] then return propertyCache[propertyId] end
    local property = MySQL.single.await('SELECT * FROM properties WHERE id = ?', {propertyId})
    if property then
        propertyCache[propertyId] = property
    end
    return property
end

--- Invalidate a specific property from cache
---@param propertyId number
function invalidateProperty(propertyId)
    propertyCache[propertyId] = nil
end

--- Invalidate all properties from cache
function invalidateAllProperties()
    propertyCache = {}
end

--- Convert absolute coordinates inside a shell to relative offset coords
---@param propertyCoords vector3
---@param absoluteCoords vector3
---@return vector3
function getRelativeCoords(propertyCoords, absoluteCoords)
    return vec3(
        absoluteCoords.x - propertyCoords.x,
        absoluteCoords.y - propertyCoords.y,
        absoluteCoords.z - (propertyCoords.z - sharedConfig.shellUndergroundOffset)
    )
end

--- Rebuild the coords cache from DB
local function rebuildCoordsCache()
    local result = MySQL.query.await('SELECT coords FROM properties GROUP BY coords')
    coordsCache = {}
    if not result then return end
    for i = 1, #result do
        local coords = json.decode(result[i].coords)
        coordsCache[i] = vec3(coords.x, coords.y, coords.z)
    end
end

--- Determine interior type for a property
---@param property table
---@return string 'shell'|'ipl'|'mlo'
local function getInteriorType(property)
    -- Use stored interior_type if available (v2 migration)
    if property.interior_type and property.interior_type ~= '' then
        return property.interior_type
    end
    -- Fallback: numeric = shell, string = ipl
    if tonumber(property.interior) ~= nil then
        return 'shell'
    end
    return 'ipl'
end

--- Allocate a routing bucket for an instanced property
---@param propertyId number
---@return number
local function allocateRoutingBucket(propertyId)
    -- Check if property already has a stored bucket
    local property = getProperty(propertyId)
    if property and property.routing_bucket then
        return property.routing_bucket
    end
    -- Allocate a new one based on property ID (deterministic)
    local bucket = 1000 + propertyId
    MySQL.update('UPDATE properties SET routing_bucket = ? WHERE id = ? AND routing_bucket IS NULL', {bucket, propertyId})
    invalidateProperty(propertyId)
    return bucket
end

--- Safely call an export, returning nil on failure
---@param resourceName string
---@param exportName string
---@return function|nil
local function safeExport(resourceName, exportName)
    if GetResourceState(resourceName) ~= 'started' then return nil end
    local success, result = pcall(function()
        return exports[resourceName][exportName]
    end)
    if success then return result end
    return nil
end

-- =============================================================================
-- ox_inventory Hook
-- =============================================================================

exports.ox_inventory:registerHook('openInventory', function(payload)
    local source = payload.source
    local propertyName, ownerIdentifier = payload.inventoryId:match("^qbx_properties_([^:]+):([^:]+)$")

    if not enteredProperty[source] then return false end

    local result = MySQL.single.await('SELECT `id` FROM `properties` WHERE `property_name` = ? AND `owner` = ?', {propertyName, ownerIdentifier})

    return result and result.id == enteredProperty[source]
end, {
    inventoryFilter = {
        '^qbx_properties_[%w]+',
    }
})

-- =============================================================================
-- Enter Property
-- =============================================================================

function EnterProperty(playerSource, id, isSpawn)
    local property = getProperty(id)
    if not property then return end

    local propertyCoords = json.decode(property.coords)
    propertyCoords = vec3(propertyCoords.x, propertyCoords.y, propertyCoords.z)
    local playerCoords = GetEntityCoords(GetPlayerPed(playerSource))
    if not isSpawn and #(playerCoords - propertyCoords) > 8.0 then return end

    local player = exports.qbx_core:GetPlayer(playerSource)
    if not player then return end
    citizenid[playerSource] = player.PlayerData.citizenid

    local interactions = {}
    local interiorType = getInteriorType(property)
    local isInteriorShell = interiorType == 'shell'
    local isMLO = interiorType == 'mlo'

    -- Register stashes
    local stashes = json.decode(property.stash_options)
    if stashes then
        for i = 1, #stashes do
            local stashCoords = isInteriorShell and CalculateOffsetCoords(propertyCoords, stashes[i].coords) or stashes[i].coords
            interactions[#interactions + 1] = {
                type = 'stash',
                coords = vec3(stashCoords.x, stashCoords.y, stashCoords.z)
            }
            exports.ox_inventory:RegisterStash(string.format('qbx_properties_%s', property.property_name), string.format('Property: %s', property.property_name), stashes[i].slots, stashes[i].maxWeight, property.owner)
        end
    end

    -- Spawn shell interior (only for shell type)
    if isInteriorShell then
        TriggerClientEvent('qbx_properties:client:createInterior', playerSource, tonumber(property.interior), vec3(propertyCoords.x, propertyCoords.y, propertyCoords.z - sharedConfig.shellUndergroundOffset))
    end

    -- Handle routing bucket for MLO interiors
    if isMLO then
        local bucket = allocateRoutingBucket(id)
        SetPlayerRoutingBucket(playerSource, bucket)
    end

    -- Build interactions from interact_options
    local interactData = json.decode(property.interact_options)
    if interactData then
        for i = 1, #interactData do
            local coords = isInteriorShell and CalculateOffsetCoords(propertyCoords, interactData[i].coords) or interactData[i].coords
            interactions[#interactions + 1] = {
                type = interactData[i].type,
                coords = vec3(coords.x, coords.y, coords.z)
            }
            if interactData[i].type == 'exit' then
                if isMLO and property.mlo_coords then
                    -- For MLO, use the MLO interior exit point
                    local mloCoords = json.decode(property.mlo_coords)
                    if mloCoords and mloCoords.exit then
                        SetEntityCoords(GetPlayerPed(playerSource), mloCoords.exit.x, mloCoords.exit.y, mloCoords.exit.z, false, false, false, false)
                        if mloCoords.exit.w then
                            SetEntityHeading(GetPlayerPed(playerSource), mloCoords.exit.w)
                        end
                    else
                        SetEntityCoords(GetPlayerPed(playerSource), coords.x, coords.y, coords.z, false, false, false, false)
                        if coords.w then SetEntityHeading(GetPlayerPed(playerSource), coords.w) end
                    end
                else
                    SetEntityCoords(GetPlayerPed(playerSource), coords.x, coords.y, coords.z, false, false, false, false)
                    if coords.w then SetEntityHeading(GetPlayerPed(playerSource), coords.w) end
                end
            end
        end
    end

    -- Load dynamic interactions from property_interactions table
    local dynamicInteractions = MySQL.query.await('SELECT `type`, `label`, `coords`, `metadata` FROM `property_interactions` WHERE `property_id` = ?', {id})
    if dynamicInteractions then
        for i = 1, #dynamicInteractions do
            local di = dynamicInteractions[i]
            local diCoords = json.decode(di.coords)
            interactions[#interactions + 1] = {
                type = di.type,
                label = di.label,
                coords = vec3(diCoords.x, diCoords.y, diCoords.z),
                metadata = di.metadata and json.decode(di.metadata) or nil,
            }
        end
    end

    -- Track player
    enteredProperty[playerSource] = id
    insideProperty[id] = insideProperty[id] or {}
    insideProperty[id][#insideProperty[id] + 1] = playerSource

    -- Conceal players (skip for MLO with routing buckets — isolation is automatic)
    if not isMLO then
        lib.triggerClientEvent('qbx_properties:client:concealPlayers', insideProperty[id], insideProperty[id])
    end

    player.Functions.SetMetaData('currentPropertyId', id)

    -- Load decorations
    local decorations = MySQL.query.await('SELECT `id`, `model`, `coords`, `rotation` FROM `properties_decorations` WHERE `property_id` = ?', {id})
    if decorations then
        for i = 1, #decorations do
            local temp = json.decode(decorations[i].coords)
            decorations[i].coords = isInteriorShell and CalculateOffsetCoords(propertyCoords, vec3(temp.x, temp.y, temp.z)) or vec3(temp.x, temp.y, temp.z)
            temp = json.decode(decorations[i].rotation)
            decorations[i].rotation = vec3(temp.x, temp.y, temp.z)
        end
        TriggerClientEvent('qbx_properties:client:loadDecorations', playerSource, decorations)
    end

    TriggerClientEvent('qbx_properties:client:updateInteractions', playerSource, interactions, property.interior, type(property.rent_interval) == 'number')

    logger.log({
        source = playerSource,
        event = 'qbx_properties:server:enterProperty',
        message = locale('logs.enter_property', player.PlayerData.citizenid, property.property_name),
        webhook = config.discordWebhook
    })
end

-- =============================================================================
-- Exit Property
-- =============================================================================

---@param playerSource integer
---@param isLogout? boolean
function exitProperty(playerSource, isLogout)
    if not enteredProperty[playerSource] then return end

    local propertyId = enteredProperty[playerSource]
    local property = getProperty(propertyId)

    TriggerClientEvent('qbx_properties:client:unloadProperty', playerSource)
    TriggerClientEvent('qbx_properties:client:revealPlayers', playerSource)

    -- Reset routing bucket for MLO
    if property then
        local interiorType = getInteriorType(property)
        if interiorType == 'mlo' then
            SetPlayerRoutingBucket(playerSource, 0)
        end
    end

    if not isLogout and property then
        local enterCoords = json.decode(property.coords)
        SetEntityCoords(GetPlayerPed(playerSource), enterCoords.x, enterCoords.y, enterCoords.z, false, false, false, false)
    end

    removeFromArray(insideProperty[propertyId], playerSource)

    if insideProperty[propertyId] and #insideProperty[propertyId] > 0 then
        local interiorType = property and getInteriorType(property) or 'shell'
        if interiorType ~= 'mlo' then
            lib.triggerClientEvent('qbx_properties:client:concealPlayers', insideProperty[propertyId], insideProperty[propertyId])
        end
    end

    enteredProperty[playerSource] = nil

    if isLogout then return end

    local player = exports.qbx_core:GetPlayer(playerSource)
    if not player then return end

    player.Functions.SetMetaData('currentPropertyId', nil)

    logger.log({
        source = playerSource,
        event = 'qbx_properties:server:exitProperty',
        message = locale('logs.exit_property', player.PlayerData.citizenid, propertyId),
        webhook = config.discordWebhook
    })
end

RegisterNetEvent('qbx_properties:server:exitProperty', function()
    exitProperty(source --[[@as number]])
end)

AddEventHandler('QBCore:Server:OnPlayerUnload', function(source)
    exitProperty(source, true)
end)

-- =============================================================================
-- Property Loading Callbacks
-- =============================================================================

lib.callback.register('qbx_properties:callback:loadProperties', function()
    if #coordsCache == 0 then
        rebuildCoordsCache()
    end
    return coordsCache
end)

lib.callback.register('qbx_properties:callback:requestProperties', function(_, propertyCoords)
    return MySQL.query.await('SELECT property_name, owner, id, price, rent_interval, keyholders, building_id, unit_number FROM properties WHERE coords = ?', {json.encode(propertyCoords)})
end)

-- =============================================================================
-- Enter / Ring / Doorbell
-- =============================================================================

RegisterNetEvent('qbx_properties:server:enterProperty', function(data)
    local playerSource = source --[[@as number]]
    local player = exports.qbx_core:GetPlayer(playerSource)
    if not player then return end
    local propertyId = data.id
    if not hasAccess(player.PlayerData.citizenid, propertyId) then return end

    EnterProperty(playerSource, propertyId, data.isSpawn)
end)

RegisterNetEvent('qbx_properties:server:ringProperty', function(data)
    local playerSource = source --[[@as number]]
    local propertyId = data.id
    local property = getProperty(propertyId)
    if not property then return end

    local owner = exports.qbx_core:GetPlayerByCitizenId(property.owner)

    ring[propertyId] = ring[propertyId] or {}
    if not lib.table.contains(ring[propertyId], playerSource) then
        ring[propertyId][#ring[propertyId] + 1] = playerSource
        SetTimeout(300000, function()
            removeFromArray(ring[propertyId], playerSource)
        end)
    end
    if owner and enteredProperty[owner.PlayerData.source] == propertyId then
        exports.qbx_core:Notify(owner.PlayerData.source, locale('notify.someone_at_door'))
    end
end)

-- =============================================================================
-- Key Management
-- =============================================================================

lib.callback.register('qbx_properties:callback:requestKeyHolders', function(source)
    local propertyId = enteredProperty[source]
    if not propertyId then return {} end
    local property = getProperty(propertyId)
    if not property then return {} end
    local player = exports.qbx_core:GetPlayer(source)

    if player.PlayerData.citizenid ~= property.owner then return {} end

    local keyholders = json.decode(property.keyholders)
    local currentholders = {}
    if type(keyholders) ~= 'table' then return currentholders end
    for i = 1, #keyholders do
        local offlinePlayer = exports.qbx_core:GetOfflinePlayer(keyholders[i])
        if offlinePlayer then
            currentholders[#currentholders + 1] = {
                citizenid = offlinePlayer.PlayerData.citizenid,
                name = offlinePlayer.PlayerData.charinfo.firstname .. ' ' .. offlinePlayer.PlayerData.charinfo.lastname
            }
        end
    end
    return currentholders
end)

lib.callback.register('qbx_properties:callback:requestPotentialKeyholders', function(source)
    local propertyId = enteredProperty[source]
    if not propertyId then return {} end
    local property = getProperty(propertyId)
    if not property then return {} end
    local owner = exports.qbx_core:GetPlayer(source)

    if owner.PlayerData.citizenid ~= property.owner then return {} end

    local players = insideProperty[propertyId]
    local insidePlayers = {}
    if not players then return insidePlayers end
    for i = 1, #players do
        local player = exports.qbx_core:GetPlayer(players[i])
        if player and not hasAccess(player.PlayerData.citizenid, propertyId) then
            insidePlayers[#insidePlayers + 1] = {
                citizenid = player.PlayerData.citizenid,
                name = player.PlayerData.charinfo.firstname .. ' ' .. player.PlayerData.charinfo.lastname
            }
        end
    end
    return insidePlayers
end)

lib.callback.register('qbx_properties:callback:requestRingers', function(source)
    local propertyId = enteredProperty[source]
    if not propertyId then return {} end
    local players = ring[propertyId] or {}
    local ringers = {}
    for i = 1, #players do
        local player = exports.qbx_core:GetPlayer(players[i])
        if player then
            ringers[#ringers + 1] = {
                citizenid = player.PlayerData.citizenid,
                name = player.PlayerData.charinfo.firstname .. ' ' .. player.PlayerData.charinfo.lastname
            }
        end
    end
    return ringers
end)

lib.callback.register('qbx_properties:callback:checkAccess', function(source)
    local propertyId = enteredProperty[source]
    if not propertyId then return false end
    local property = getProperty(propertyId)
    if not property then return false end
    return property.owner == exports.qbx_core:GetPlayer(source).PlayerData.citizenid
end)

RegisterNetEvent('qbx_properties:server:letRingerIn', function(visitorCid)
    local playerSource = source --[[@as number]]
    local player = exports.qbx_core:GetPlayer(playerSource)
    local propertyId = enteredProperty[playerSource]
    if not propertyId then return end
    local property = getProperty(propertyId)
    if not property then return end

    if player.PlayerData.citizenid ~= property.owner then return end

    local visitor = exports.qbx_core:GetPlayerByCitizenId(visitorCid)
    if not visitor then return end

    EnterProperty(visitor.PlayerData.source, propertyId)
    removeFromArray(ring[propertyId], visitor.PlayerData.source)
end)

RegisterNetEvent('qbx_properties:server:addKeyholder', function(keyholderCid)
    local playerSource = source --[[@as number]]
    local owner = exports.qbx_core:GetPlayer(playerSource)
    local propertyId = enteredProperty[playerSource]
    if not propertyId then return end
    local property = getProperty(propertyId)
    if not property then return end

    if owner.PlayerData.citizenid ~= property.owner then return end

    local keyholders = json.decode(property.keyholders)
    if type(keyholders) ~= 'table' then keyholders = {} end
    if lib.table.contains(keyholders, keyholderCid) then return end
    keyholders[#keyholders + 1] = keyholderCid
    MySQL.Sync.execute('UPDATE properties SET keyholders = ? WHERE id = ?', {json.encode(keyholders), propertyId})
    invalidateProperty(propertyId)

    local keyholder = exports.qbx_core:GetPlayerByCitizenId(keyholderCid)
    if keyholder then
        exports.qbx_core:Notify(playerSource, keyholder.PlayerData.charinfo.firstname.. locale('notify.keyholder'))
        exports.qbx_core:Notify(keyholder.PlayerData.source, locale('notify.added_as_keyholder'))
    end

    -- Re-register garage with updated keyholders
    RegisterPropertyGarages(propertyId)

    logger.log({
        source = playerSource,
        event = 'qbx_properties:server:addKeyholder',
        message = locale('logs.added_keyholder', keyholderCid, propertyId),
        webhook = config.discordWebhook
    })
end)

RegisterNetEvent('qbx_properties:server:removeKeyholder', function(keyholderCid)
    local playerSource = source --[[@as number]]
    local owner = exports.qbx_core:GetPlayer(playerSource)
    local propertyId = enteredProperty[playerSource]
    if not propertyId then return end
    local property = getProperty(propertyId)
    if not property then return end

    if owner.PlayerData.citizenid ~= property.owner then return end

    local keyholders = json.decode(property.keyholders)
    if type(keyholders) ~= 'table' then return end
    if not lib.table.contains(keyholders, keyholderCid) then return end

    for i = #keyholders, 1, -1 do
        if keyholders[i] == keyholderCid then
            table.remove(keyholders, i)
            break
        end
    end

    MySQL.Sync.execute('UPDATE properties SET keyholders = ? WHERE id = ?', {json.encode(keyholders), propertyId})
    invalidateProperty(propertyId)

    local keyholder = exports.qbx_core:GetOfflinePlayer(keyholderCid)
    if keyholder then
        exports.qbx_core:Notify(playerSource, keyholder.PlayerData.charinfo.firstname.. locale('notify.removed_as_keyholder'))
    end

    -- Re-register garage with updated keyholders
    RegisterPropertyGarages(propertyId)

    logger.log({
        source = playerSource,
        event = 'qbx_properties:server:removeKeyholder',
        message = locale('logs.removed_keyholder', keyholderCid, propertyId),
        webhook = config.discordWebhook
    })
end)

-- =============================================================================
-- Logout / Stash
-- =============================================================================

RegisterNetEvent('qbx_properties:server:logoutProperty', function()
    local playerSource = source --[[@as number]]
    local propertyId = enteredProperty[playerSource]
    if not propertyId then return end

    local property = getProperty(propertyId)
    if not property then return end
    local player = exports.qbx_core:GetPlayer(playerSource)
    if not player then return end

    -- Allow keyholders to also logout (not just owner)
    if not hasAccess(player.PlayerData.citizenid, propertyId) then return end

    TriggerClientEvent('qbx_properties:client:unloadProperty', playerSource)
    TriggerClientEvent('qbx_properties:client:revealPlayers', playerSource)

    -- Reset routing bucket for MLO
    local interiorType = getInteriorType(property)
    if interiorType == 'mlo' then
        SetPlayerRoutingBucket(playerSource, 0)
    end

    removeFromArray(insideProperty[propertyId], playerSource)

    if insideProperty[propertyId] and #insideProperty[propertyId] > 0 and interiorType ~= 'mlo' then
        lib.triggerClientEvent('qbx_properties:client:concealPlayers', insideProperty[propertyId], insideProperty[propertyId])
    end

    enteredProperty[playerSource] = nil
    exports.qbx_core:Logout(playerSource)
    Wait(50)
    local coords = json.decode(property.coords)
    MySQL.update('UPDATE players SET position = ? WHERE citizenid = ?', { json.encode(vec4(coords.x, coords.y, coords.z, 0.0)), player.PlayerData.citizenid })
end)

RegisterNetEvent('qbx_properties:server:openStash', function()
    local playerSource = source --[[@as number]]
    local propertyId = enteredProperty[playerSource]
    if not propertyId then return end
    local player = exports.qbx_core:GetPlayer(playerSource)
    if not hasAccess(player.PlayerData.citizenid, propertyId) then return end

    local property = getProperty(propertyId)
    if not property then return end
    exports.ox_inventory:forceOpenInventory(playerSource, 'stash', { id = string.format('qbx_properties_%s', property.property_name) })
end)

-- =============================================================================
-- Player Disconnect
-- =============================================================================

AddEventHandler('playerDropped', function ()
    local playerSource = source --[[@as number]]

    if not enteredProperty[playerSource] then return end

    local propertyId = enteredProperty[playerSource]
    local property = getProperty(propertyId)

    -- Reset routing bucket
    if property then
        local interiorType = getInteriorType(property)
        if interiorType == 'mlo' then
            pcall(SetPlayerRoutingBucket, playerSource, 0)
        end
    end

    removeFromArray(insideProperty[propertyId], playerSource)

    Wait(50)
    if property then
        local coords = json.decode(property.coords)
        MySQL.update('UPDATE players SET position = ? WHERE citizenid = ?', { json.encode(vec4(coords.x, coords.y, coords.z, 0.0)), citizenid[playerSource] })
    end

    enteredProperty[playerSource] = nil
    citizenid[playerSource] = nil
end)

-- =============================================================================
-- Garage System (Abstracted)
-- =============================================================================

--- Detect which garage resource is available
---@return string|nil 'qbx_garages'|'jg-advancedgarages'|nil
local function detectGarageResource()
    local provider = config.garageProvider or 'auto'
    if provider == 'qbx_garages' then
        return GetResourceState('qbx_garages') == 'started' and 'qbx_garages' or nil
    elseif provider == 'jg-advancedgarages' then
        return GetResourceState('jg-advancedgarages') == 'started' and 'jg-advancedgarages' or nil
    end

    -- 'auto' or fallback
    if GetResourceState('qbx_garages') == 'started' then
        return 'qbx_garages'
    end
    if GetResourceState('jg-advancedgarages') == 'started' then
        return 'jg-advancedgarages'
    end
    return nil
end

--- Register garages for a property (handles both qbx_garages and jg-advancedgarages)
---@param propertyId number
function RegisterPropertyGarages(propertyId)
    local garageResource = detectGarageResource()
    if not garageResource then return end

    local property = getProperty(propertyId)
    if not property or not property.owner then return end

    local keyholders = json.decode(property.keyholders)
    if type(keyholders) ~= 'table' then keyholders = {} end
    local owner = property.owner

    -- Check for garages in the new property_garages table
    local garages = MySQL.query.await('SELECT * FROM property_garages WHERE property_id = ?', {propertyId})

    -- Fallback to legacy garage JSON column
    if (not garages or #garages == 0) and property.garage then
        local legacyGarage = json.decode(property.garage)
        if legacyGarage then
            garages = {{
                id = 0,
                property_id = propertyId,
                label = property.property_name,
                coords = property.garage,
                heading = legacyGarage.w or 0.0,
                vehicle_type = 'car',
            }}
        end
    end

    if not garages then return end

    for i = 1, #garages do
        local garage = garages[i]
        local garageName = string.format('property_%s_%d', string.gsub(string.lower(property.property_name), ' ', '_'), garage.id or i)
        local garageCoords = type(garage.coords) == 'string' and json.decode(garage.coords) or garage.coords

        if garageResource == 'qbx_garages' then
            local success, err = pcall(function()
                exports.qbx_garages:RegisterGarage(garageName, {
                    label = garage.label or property.property_name,
                    vehicleType = garage.vehicle_type or 'car',
                    accessPoints = {
                        {
                            coords = vec4(garageCoords.x, garageCoords.y, garageCoords.z, garage.heading or garageCoords.w or 0.0),
                        }
                    },
                    canAccess = function(src)
                        -- Live access check — always reads current data
                        local p = exports.qbx_core:GetPlayer(src)
                        if not p then return false end
                        return hasAccess(p.PlayerData.citizenid, propertyId)
                    end
                })
            end)
            if not success then
                print(string.format('[qbx_properties] Failed to register garage %s via qbx_garages: %s', garageName, tostring(err)))
            end
        elseif garageResource == 'jg-advancedgarages' then
            -- jg-advancedgarages integration — attempt to use common exports
            local success, err = pcall(function()
                exports['jg-advancedgarages']:RegisterGarage(garageName, {
                    label = garage.label or property.property_name,
                    type = garage.vehicle_type or 'car',
                    coords = vec4(garageCoords.x, garageCoords.y, garageCoords.z, garage.heading or garageCoords.w or 0.0),
                    canAccess = function(src)
                        local p = exports.qbx_core:GetPlayer(src)
                        if not p then return false end
                        return hasAccess(p.PlayerData.citizenid, propertyId)
                    end
                })
            end)
            if not success then
                print(string.format('[qbx_properties] Failed to register garage %s via jg-advancedgarages: %s', garageName, tostring(err)))
            end
        end
    end
end

--- Register garages for all owned properties
local function registerAllGarages()
    local garageResource = detectGarageResource()
    if not garageResource then
        print('[qbx_properties] No garage resource detected (qbx_garages or jg-advancedgarages). Garages disabled.')
        return
    end
    print(string.format('[qbx_properties] Detected garage resource: %s', garageResource))

    -- Register from new property_garages table
    local garageProperties = MySQL.query.await('SELECT DISTINCT property_id FROM property_garages')
    local registered = {}
    if garageProperties then
        for i = 1, #garageProperties do
            RegisterPropertyGarages(garageProperties[i].property_id)
            registered[garageProperties[i].property_id] = true
        end
    end

    -- Also register legacy garages from the JSON column
    local legacyProperties = MySQL.query.await('SELECT id FROM properties WHERE owner IS NOT NULL AND garage IS NOT NULL')
    if legacyProperties then
        for i = 1, #legacyProperties do
            if not registered[legacyProperties[i].id] then
                RegisterPropertyGarages(legacyProperties[i].id)
            end
        end
    end
end

-- =============================================================================
-- Rent System (Legacy support — new system in server/rentals.lua)
-- =============================================================================

local function startRentThread(propertyId)
    if not propertyId then
        print('[qbx_properties] WARNING: startRentThread called without propertyId')
        return
    end
    CreateThread(function()
        while true do
            local property = MySQL.single.await('SELECT owner, price, rent_interval, property_name FROM properties WHERE id = ?', {propertyId})
            if not property or not property.owner then break end

            local player = exports.qbx_core:GetPlayerByCitizenId(property.owner) or exports.qbx_core:GetOfflinePlayer(property.owner)
            if not player then print(string.format('[qbx_properties] %s does not exist anymore, consider checking property id %s', property.owner, propertyId)) break end

            if player.Offline then
                player.PlayerData.money.bank = player.PlayerData.money.bank - property.price
                if player.PlayerData.money.bank < 0 then break end
                exports.qbx_core:SaveOffline(player.PlayerData)
            else
                if not player.Functions.RemoveMoney('bank', property.price, string.format('Rent for %s', property.property_name)) then
                    exports.qbx_core:Notify(player.PlayerData.source, string.format('Not enough money to pay rent for %s', property.property_name), 'error')
                    break
                end
            end

            Wait(property.rent_interval * 3600000)
        end

        MySQL.update('UPDATE properties SET owner = ?, keyholders = JSON_OBJECT() WHERE id = ?', {nil, propertyId})
        invalidateProperty(propertyId)

        -- Evict all players inside
        if insideProperty[propertyId] then
            for j = #insideProperty[propertyId], 1, -1 do
                exitProperty(insideProperty[propertyId][j])
            end
        end
    end)
end

RegisterNetEvent('qbx_properties:server:rentProperty', function(propertyId)
    local playerSource = source --[[@as number]]
    local player = exports.qbx_core:GetPlayer(playerSource)
    if not player then return end
    local playerCoords = GetEntityCoords(GetPlayerPed(playerSource))
    local property = MySQL.single.await('SELECT owner, price, property_name, coords, rent_interval, keyholders, garage FROM properties WHERE id = ?', {propertyId})
    if not property then return end
    local propertyCoords = json.decode(property.coords)
    if #(playerCoords - vec3(propertyCoords.x, propertyCoords.y, propertyCoords.z)) > 8.0 then return end
    if property.owner then return end
    if not property.rent_interval then return end

    if player.PlayerData.money.bank < property.price then
        exports.qbx_core:Notify(playerSource, 'Not enough money to rent property.', 'error')
        return
    end

    MySQL.update('UPDATE properties SET owner = ? WHERE id = ?', {player.PlayerData.citizenid, propertyId})
    invalidateProperty(propertyId)

    RegisterPropertyGarages(propertyId)

    exports.qbx_core:Notify(playerSource, string.format('Successfully started renting %s', property.property_name), 'success')
    startRentThread(propertyId)

    logger.log({
        source = playerSource,
        event = 'qbx_properties:server:rentProperty',
        message = locale('logs.rent_property', player.PlayerData.citizenid, propertyId),
        webhook = config.discordWebhook
    })
end)

-- =============================================================================
-- Buy Property
-- =============================================================================

RegisterNetEvent('qbx_properties:server:buyProperty', function(propertyId)
    local playerSource = source --[[@as number]]
    local player = exports.qbx_core:GetPlayer(playerSource)
    if not player then return end
    local playerCoords = GetEntityCoords(GetPlayerPed(playerSource))
    local property = MySQL.single.await('SELECT owner, price, property_name, coords, keyholders, garage FROM properties WHERE id = ?', {propertyId})
    if not property then return end
    local propertyCoords = json.decode(property.coords)

    if #(playerCoords - vec3(propertyCoords.x, propertyCoords.y, propertyCoords.z)) > 8.0 or property.owner then return end

    if not player.Functions.RemoveMoney('cash', property.price, string.format('Purchased %s', property.property_name)) and not player.Functions.RemoveMoney('bank', property.price, string.format('Purchased %s', property.property_name)) then
        exports.qbx_core:Notify(playerSource, 'Not enough money to purchase property.', 'error')
        return
    end

    MySQL.update('UPDATE properties SET owner = ? WHERE id = ?', {player.PlayerData.citizenid, propertyId})
    invalidateProperty(propertyId)

    RegisterPropertyGarages(propertyId)

    exports.qbx_core:Notify(playerSource, string.format('Successfully purchased %s for $%s', property.property_name, property.price))

    logger.log({
        source = playerSource,
        event = 'qbx_properties:server:buyProperty',
        message = locale('logs.buy_property', player.PlayerData.citizenid, propertyId),
        webhook = config.discordWebhook
    })
end)

-- =============================================================================
-- Sell / Transfer Property
-- =============================================================================

RegisterNetEvent('qbx_properties:server:sellProperty', function(propertyId)
    local playerSource = source --[[@as number]]
    local player = exports.qbx_core:GetPlayer(playerSource)
    if not player then return end
    local property = getProperty(propertyId)
    if not property then return end
    if property.owner ~= player.PlayerData.citizenid then return end

    -- Refund percentage (configurable, default 50%)
    local refundPercent = config.sellRefundPercent or 50
    local refundAmount = math.floor(property.price * (refundPercent / 100))

    -- Evict everyone
    if insideProperty[propertyId] then
        for j = #insideProperty[propertyId], 1, -1 do
            exitProperty(insideProperty[propertyId][j])
        end
    end

    -- Clear ownership
    MySQL.update.await('UPDATE properties SET owner = ?, keyholders = JSON_OBJECT() WHERE id = ?', {nil, propertyId})
    invalidateProperty(propertyId)

    -- Refund
    player.Functions.AddMoney('bank', refundAmount, string.format('Sold property %s', property.property_name))

    exports.qbx_core:Notify(playerSource, string.format('Sold %s for $%s', property.property_name, refundAmount), 'success')

    logger.log({
        source = playerSource,
        event = 'qbx_properties:server:sellProperty',
        message = string.format('Player %s sold property %s (id: %s) for $%s', player.PlayerData.citizenid, property.property_name, propertyId, refundAmount),
        webhook = config.discordWebhook
    })
end)

RegisterNetEvent('qbx_properties:server:transferProperty', function(propertyId, targetCitizenId)
    local playerSource = source --[[@as number]]
    local player = exports.qbx_core:GetPlayer(playerSource)
    if not player then return end
    local property = getProperty(propertyId)
    if not property then return end
    if property.owner ~= player.PlayerData.citizenid then return end

    -- Verify target exists
    local targetPlayer = exports.qbx_core:GetPlayerByCitizenId(targetCitizenId) or exports.qbx_core:GetOfflinePlayer(targetCitizenId)
    if not targetPlayer then
        exports.qbx_core:Notify(playerSource, 'Player not found.', 'error')
        return
    end

    -- Evict everyone
    if insideProperty[propertyId] then
        for j = #insideProperty[propertyId], 1, -1 do
            exitProperty(insideProperty[propertyId][j])
        end
    end

    -- Transfer ownership
    MySQL.update.await('UPDATE properties SET owner = ?, keyholders = JSON_OBJECT() WHERE id = ?', {targetCitizenId, propertyId})
    invalidateProperty(propertyId)

    RegisterPropertyGarages(propertyId)

    exports.qbx_core:Notify(playerSource, string.format('Transferred %s to %s', property.property_name, targetCitizenId), 'success')

    local onlineTarget = exports.qbx_core:GetPlayerByCitizenId(targetCitizenId)
    if onlineTarget then
        exports.qbx_core:Notify(onlineTarget.PlayerData.source, string.format('You received property: %s', property.property_name), 'success')
    end

    logger.log({
        source = playerSource,
        event = 'qbx_properties:server:transferProperty',
        message = string.format('Player %s transferred property %s to %s', player.PlayerData.citizenid, property.property_name, targetCitizenId),
        webhook = config.discordWebhook
    })
end)

-- =============================================================================
-- Stop Renting
-- =============================================================================

RegisterNetEvent('qbx_properties:server:stopRenting', function()
    local playerSource = source --[[@as number]]
    local player = exports.qbx_core:GetPlayer(playerSource)
    if not player then return end
    local propertyId = enteredProperty[playerSource]
    if not propertyId then return end
    local property = getProperty(propertyId)
    if not property then return end
    if player.PlayerData.citizenid ~= property.owner then return end

    exports.qbx_core:Notify(player.PlayerData.source, string.format('You stopped your rental contract for %s', property.property_name), 'success')
    MySQL.update.await('UPDATE properties SET owner = ?, keyholders = JSON_OBJECT() WHERE id = ?', {nil, propertyId})
    invalidateProperty(propertyId)

    if insideProperty[propertyId] then
        for j = #insideProperty[propertyId], 1, -1 do
            exitProperty(insideProperty[propertyId][j])
        end
    end

    logger.log({
        source = player.PlayerData.source,
        event = 'qbx_properties:server:stopRenting',
        message = locale('logs.stop_renting', player.PlayerData.citizenid, propertyId),
        webhook = config.discordWebhook
    })
end)

-- =============================================================================
-- Decorations
-- =============================================================================

RegisterNetEvent('qbx_properties:server:addDecoration', function(hash, coords, rotation, objectId)
    local playerSource = source --[[@as number]]
    local player = exports.qbx_core:GetPlayer(playerSource)
    if not player then return end
    local propertyId = enteredProperty[playerSource]
    if not propertyId then return end
    local property = getProperty(propertyId)
    if not property then return end
    if player.PlayerData.citizenid ~= property.owner then return end

    if objectId then
        lib.triggerClientEvent('qbx_properties:client:removeDecoration', insideProperty[propertyId], objectId)
        MySQL.update.await('UPDATE properties_decorations SET coords = ?, rotation = ? WHERE id = ?', { json.encode(coords), json.encode(rotation), objectId })
        lib.triggerClientEvent('qbx_properties:client:addDecoration', insideProperty[propertyId], objectId, hash, coords, rotation)
    else
        local id = MySQL.insert.await('INSERT INTO `properties_decorations` (property_id, model, coords, rotation) VALUES (?, ?, ?, ?)', {propertyId, hash, json.encode(coords), json.encode(rotation)})
        lib.triggerClientEvent('qbx_properties:client:addDecoration', insideProperty[propertyId], id, hash, coords, rotation)
    end

    logger.log({
        source = player.PlayerData.source,
        event = 'qbx_properties:server:addDecoration',
        message = locale('logs.add_decoration', player.PlayerData.citizenid, hash, propertyId),
        webhook = config.discordWebhook
    })
end)

RegisterNetEvent('qbx_properties:server:removeDecoration', function(objectId)
    local playerSource = source --[[@as number]]
    local player = exports.qbx_core:GetPlayer(playerSource)
    if not player then return end
    local propertyId = enteredProperty[playerSource]
    if not propertyId then return end
    local property = getProperty(propertyId)
    if not property then return end
    if player.PlayerData.citizenid ~= property.owner then return end

    MySQL.query.await('DELETE FROM properties_decorations WHERE id = ?', {objectId})
    lib.triggerClientEvent('qbx_properties:client:removeDecoration', insideProperty[propertyId], objectId)

    logger.log({
        source = player.PlayerData.source,
        event = 'qbx_properties:server:removeDecoration',
        message = locale('logs.remove_decoration', player.PlayerData.citizenid, objectId, propertyId),
        webhook = config.discordWebhook
    })
end)

-- =============================================================================
-- Delete Property (Admin)
-- =============================================================================

RegisterNetEvent('qbx_properties:server:deleteProperty', function(propertyId)
    local playerSource = source --[[@as number]]
    local player = exports.qbx_core:GetPlayer(playerSource)
    if not player then return end

    -- Check admin permission
    if not IsPlayerAceAllowed(tostring(playerSource), 'command.deleteproperty') and player.PlayerData.job.name ~= 'realestate' then
        exports.qbx_core:Notify(playerSource, 'No permission.', 'error')
        return
    end

    local property = getProperty(propertyId)
    if not property then
        exports.qbx_core:Notify(playerSource, 'Property not found.', 'error')
        return
    end

    -- Evict everyone
    if insideProperty[propertyId] then
        for j = #insideProperty[propertyId], 1, -1 do
            exitProperty(insideProperty[propertyId][j])
        end
    end

    -- Delete (cascades to decorations, garages, interactions, rentals)
    MySQL.query.await('DELETE FROM properties WHERE id = ?', {propertyId})
    invalidateProperty(propertyId)
    rebuildCoordsCache()

    -- Notify all clients to refresh their property list
    TriggerClientEvent('qbx_properties:client:refreshProperties', -1)

    exports.qbx_core:Notify(playerSource, string.format('Deleted property: %s', property.property_name), 'success')

    logger.log({
        source = playerSource,
        event = 'qbx_properties:server:deleteProperty',
        message = string.format('Player %s deleted property %s (id: %s)', player.PlayerData.citizenid, property.property_name, propertyId),
        webhook = config.discordWebhook
    })
end)

-- =============================================================================
-- Initialization
-- =============================================================================

Citizen.CreateThreadNow(function()
    -- Run migrations
    local sql1 = LoadResourceFile(cache.resource, 'property.sql')
    local sql2 = LoadResourceFile(cache.resource, 'decorations.sql')
    local sql3 = LoadResourceFile(cache.resource, 'property_garages.sql')
    local sql4 = LoadResourceFile(cache.resource, 'migration_v2.sql')

    MySQL.query.await(sql1)
    MySQL.query.await(sql2)
    MySQL.query.await(sql3)

    -- Run v2 migration (each statement separately due to multi-statement support)
    if sql4 then
        -- Remove multi-line comments first if any
        local cleanSql = sql4:gsub('/%*.-%*/', '')
        for statement in cleanSql:gmatch('([^;]+);') do
            -- Trim comments line by line
            local lines = {}
            for line in statement:gmatch('[^\r\n]+') do
                local cleanLine = line:gsub('%-%-.*$', ''):match('^%s*(.-)%s*$')
                if cleanLine and #cleanLine > 0 then
                    lines[#lines + 1] = cleanLine
                end
            end
            local trimmed = table.concat(lines, ' ')
            if #trimmed > 0 then
                local success, err = pcall(MySQL.query.await, trimmed)
                if not success then
                    print(string.format('[qbx_properties] Migration statement warning: %s', tostring(err)))
                end
            end
        end
    end

    -- Migrate legacy garages from JSON column to property_garages table
    local legacyGarages = MySQL.query.await('SELECT id, property_name, garage FROM properties WHERE garage IS NOT NULL')
    if legacyGarages then
        for i = 1, #legacyGarages do
            local existing = MySQL.single.await('SELECT id FROM property_garages WHERE property_id = ?', {legacyGarages[i].id})
            if not existing then
                local garageData = json.decode(legacyGarages[i].garage)
                if garageData then
                    MySQL.insert.await('INSERT INTO property_garages (property_id, label, coords, heading, vehicle_type) VALUES (?, ?, ?, ?, ?)', {
                        legacyGarages[i].id,
                        legacyGarages[i].property_name,
                        json.encode({ x = garageData.x, y = garageData.y, z = garageData.z }),
                        garageData.w or 0.0,
                        'car'
                    })
                end
            end
        end
    end

    -- Build coords cache
    rebuildCoordsCache()

    -- Start rent threads for legacy rentals
    local properties = MySQL.query.await('SELECT id FROM properties WHERE owner IS NOT NULL AND rent_interval IS NOT NULL')
    if properties then
        for i = 1, #properties do
            startRentThread(properties[i].id)
        end
    end

    -- Register all garages
    registerAllGarages()

    print('[qbx_properties] Initialized successfully')
end)
