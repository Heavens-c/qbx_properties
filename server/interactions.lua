local config = require 'config.server'
local logger = require '@qbx_core.modules.logger'

-- =============================================================================
-- Dynamic Interaction Management (Server)
-- =============================================================================

--- Get all dynamic interactions for a property
---@param propertyId number
---@return table
local function getPropertyInteractions(propertyId)
    return MySQL.query.await('SELECT * FROM property_interactions WHERE property_id = ? ORDER BY id', {propertyId}) or {}
end

--- Add a dynamic interaction
---@param propertyId number
---@param interactionType string
---@param coords table {x, y, z}
---@param label? string
---@param metadata? table
---@return number|nil interactionId
local function addInteraction(propertyId, interactionType, coords, label, metadata)
    local id = MySQL.insert.await(
        'INSERT INTO property_interactions (property_id, type, label, coords, metadata) VALUES (?, ?, ?, ?, ?)',
        { propertyId, interactionType, label, json.encode(coords), metadata and json.encode(metadata) or nil }
    )
    return id
end

--- Remove a dynamic interaction
---@param interactionId number
---@return boolean
local function removeInteraction(interactionId)
    local affected = MySQL.update.await('DELETE FROM property_interactions WHERE id = ?', {interactionId})
    return affected > 0
end

--- Update a dynamic interaction's position
---@param interactionId number
---@param coords table {x, y, z}
local function updateInteractionCoords(interactionId, coords)
    MySQL.update('UPDATE property_interactions SET coords = ? WHERE id = ?', {json.encode(coords), interactionId})
end

-- =============================================================================
-- Supported Interaction Types
-- =============================================================================

local INTERACTION_TYPES = {
    stash = { label = 'Stash', icon = 'box' },
    wardrobe = { label = 'Wardrobe', icon = 'shirt' },
    logout = { label = 'Logout', icon = 'bed' },
    garage = { label = 'Garage', icon = 'car' },
    storage = { label = 'Storage', icon = 'warehouse' },
    safe = { label = 'Safe', icon = 'lock' },
    crafting = { label = 'Crafting', icon = 'hammer' },
    custom = { label = 'Custom', icon = 'gear' },
}

-- =============================================================================
-- Server Events
-- =============================================================================

RegisterNetEvent('qbx_properties:server:addInteraction', function(data)
    local playerSource = source --[[@as number]]
    local player = exports.qbx_core:GetPlayer(playerSource)
    if not player then return end

    -- Must be inside a property
    if not enteredProperty or not enteredProperty[playerSource] then
        exports.qbx_core:Notify(playerSource, 'You must be inside a property.', 'error')
        return
    end

    local propertyId = enteredProperty[playerSource]

    -- Check ownership or admin
    local property = getProperty(propertyId)
    if not property then return end
    if property.owner ~= player.PlayerData.citizenid and not IsPlayerAceAllowed(tostring(playerSource), 'command.manageinteractions') then
        exports.qbx_core:Notify(playerSource, 'You must be the property owner.', 'error')
        return
    end

    -- Validate interaction type
    if not INTERACTION_TYPES[data.type] then
        exports.qbx_core:Notify(playerSource, 'Invalid interaction type.', 'error')
        return
    end

    local isInteriorShell = tonumber(property.interior) ~= nil
    local propertyCoords = json.decode(property.coords)
    propertyCoords = vec3(propertyCoords.x, propertyCoords.y, propertyCoords.z)

    local dbCoords = isInteriorShell and getRelativeCoords(propertyCoords, vec3(data.coords.x, data.coords.y, data.coords.z)) or data.coords

    local id = addInteraction(propertyId, data.type, dbCoords, data.label, data.metadata)
    if not id then
        exports.qbx_core:Notify(playerSource, 'Failed to add interaction.', 'error')
        return
    end

    exports.qbx_core:Notify(playerSource, string.format('Added %s interaction point.', INTERACTION_TYPES[data.type].label), 'success')

    -- Notify all players inside to reload interactions
    if insideProperty and insideProperty[propertyId] then
        for _, src in ipairs(insideProperty[propertyId]) do
            TriggerClientEvent('qbx_properties:client:addDynamicInteraction', src, {
                id = id,
                type = data.type,
                label = data.label,
                coords = data.coords,
                metadata = data.metadata,
            })
        end
    end

    logger.log({
        source = playerSource,
        event = 'qbx_properties:server:addInteraction',
        message = string.format('Player %s added %s interaction to property %d', player.PlayerData.citizenid, data.type, propertyId),
        webhook = config.discordWebhook
    })
end)

RegisterNetEvent('qbx_properties:server:removeInteraction', function(interactionId)
    local playerSource = source --[[@as number]]
    local player = exports.qbx_core:GetPlayer(playerSource)
    if not player then return end

    if not enteredProperty or not enteredProperty[playerSource] then return end
    local propertyId = enteredProperty[playerSource]

    -- Check ownership or admin
    local property = MySQL.single.await('SELECT owner FROM properties WHERE id = ?', {propertyId})
    if not property then return end
    if property.owner ~= player.PlayerData.citizenid and not IsPlayerAceAllowed(tostring(playerSource), 'command.manageinteractions') then return end

    -- Verify interaction belongs to this property
    local interaction = MySQL.single.await('SELECT property_id FROM property_interactions WHERE id = ?', {interactionId})
    if not interaction or interaction.property_id ~= propertyId then return end

    removeInteraction(interactionId)

    exports.qbx_core:Notify(playerSource, 'Interaction point removed.', 'success')

    -- Notify all players inside
    if insideProperty and insideProperty[propertyId] then
        for _, src in ipairs(insideProperty[propertyId]) do
            TriggerClientEvent('qbx_properties:client:removeDynamicInteraction', src, interactionId)
        end
    end

    logger.log({
        source = playerSource,
        event = 'qbx_properties:server:removeInteraction',
        message = string.format('Player %s removed interaction %d from property %d', player.PlayerData.citizenid, interactionId, propertyId),
        webhook = config.discordWebhook
    })
end)

RegisterNetEvent('qbx_properties:server:updateInteractionCoords', function(interactionId, coords)
    local playerSource = source --[[@as number]]
    local player = exports.qbx_core:GetPlayer(playerSource)
    if not player then return end

    if not enteredProperty or not enteredProperty[playerSource] then return end
    local propertyId = enteredProperty[playerSource]

    local property = getProperty(propertyId)
    if not property then return end
    if property.owner ~= player.PlayerData.citizenid and not IsPlayerAceAllowed(tostring(playerSource), 'command.manageinteractions') then return end

    local interaction = MySQL.single.await('SELECT property_id FROM property_interactions WHERE id = ?', {interactionId})
    if not interaction or interaction.property_id ~= propertyId then return end

    local isInteriorShell = tonumber(property.interior) ~= nil
    local propertyCoords = json.decode(property.coords)
    propertyCoords = vec3(propertyCoords.x, propertyCoords.y, propertyCoords.z)

    local dbCoords = isInteriorShell and getRelativeCoords(propertyCoords, vec3(coords.x, coords.y, coords.z)) or coords

    updateInteractionCoords(interactionId, dbCoords)
    exports.qbx_core:Notify(playerSource, 'Interaction point moved.', 'success')
end)

-- =============================================================================
-- Callbacks
-- =============================================================================

lib.callback.register('qbx_properties:callback:getInteractionTypes', function()
    return INTERACTION_TYPES
end)

lib.callback.register('qbx_properties:callback:getPropertyInteractions', function(source)
    if not enteredProperty or not enteredProperty[source] then return {} end
    local propertyId = enteredProperty[source]
    return getPropertyInteractions(propertyId)
end)
