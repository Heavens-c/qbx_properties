local config = require 'config.server'
local sharedConfig = require 'config.shared'
local logger = require '@qbx_core.modules.logger'

-- =============================================================================
-- Building Management
-- =============================================================================

--- Create a new building
---@param name string
---@param coords vector3
---@param maxUnits? number
---@param createdBy? string citizenid
---@return number|nil buildingId
local function createBuilding(name, coords, maxUnits, createdBy)
    local id = MySQL.insert.await('INSERT INTO property_buildings (name, coords, max_units, created_by) VALUES (?, ?, ?, ?)', {
        name,
        json.encode(coords),
        maxUnits,
        createdBy,
    })
    return id
end

--- Get building by ID
---@param buildingId number
---@return table|nil
local function getBuilding(buildingId)
    return MySQL.single.await('SELECT * FROM property_buildings WHERE id = ?', {buildingId})
end

--- Get all buildings
---@return table
local function getAllBuildings()
    return MySQL.query.await('SELECT * FROM property_buildings') or {}
end

--- Get all units in a building
---@param buildingId number
---@return table
local function getBuildingUnits(buildingId)
    return MySQL.query.await('SELECT * FROM properties WHERE building_id = ? ORDER BY unit_number', {buildingId}) or {}
end

--- Get building occupancy stats
---@param buildingId number
---@return table {total: number, occupied: number, vacant: number}
local function getBuildingOccupancy(buildingId)
    local units = getBuildingUnits(buildingId)
    local stats = { total = #units, occupied = 0, vacant = 0 }
    for i = 1, #units do
        if units[i].owner then
            stats.occupied = stats.occupied + 1
        else
            stats.vacant = stats.vacant + 1
        end
    end
    return stats
end

--- Get next unit number for a building
---@param buildingId number
---@return string
local function getNextUnitNumber(buildingId)
    local result = MySQL.single.await('SELECT MAX(CAST(unit_number AS UNSIGNED)) as max_unit FROM properties WHERE building_id = ?', {buildingId})
    local nextNum = (result and result.max_unit or 0) + 1
    return tostring(nextNum)
end

--- Add a unit to an existing building
---@param buildingId number
---@param unitNumber? string
---@param interior string
---@param interiorType string 'shell'|'ipl'|'mlo'
---@param price number
---@param rentInterval? number
---@param mloCoords? table
---@return number|nil propertyId
local function addUnitToBuilding(buildingId, unitNumber, interior, interiorType, price, rentInterval, mloCoords)
    local building = getBuilding(buildingId)
    if not building then return nil end

    -- Check max units
    if building.max_units then
        local units = getBuildingUnits(buildingId)
        if #units >= building.max_units then return nil end
    end

    -- Auto-assign unit number if not provided
    unitNumber = unitNumber or getNextUnitNumber(buildingId)

    local buildingCoords = json.decode(building.coords)
    local propertyName = string.format('%s Unit %s', building.name, unitNumber)

    -- Build interact options from interior config
    local interactData = {}
    local stashData = {}

    local interiorConfig = sharedConfig.interiors[interior] or sharedConfig.interiors[tonumber(interior)]
    if interiorConfig then
        if interiorConfig.exit then
            interactData[#interactData + 1] = { type = 'exit', coords = interiorConfig.exit }
        end
        if interiorConfig.clothing then
            interactData[#interactData + 1] = { type = 'clothing', coords = interiorConfig.clothing }
        end
        if interiorConfig.logout then
            interactData[#interactData + 1] = { type = 'logout', coords = interiorConfig.logout }
        end
        if interiorConfig.stash then
            stashData[#stashData + 1] = {
                coords = interiorConfig.stash,
                slots = config.apartmentStash.slots,
                maxWeight = config.apartmentStash.maxWeight,
            }
        end
    end

    local id = MySQL.insert.await('INSERT INTO properties (building_id, unit_number, coords, property_name, interior, interior_type, price, rent_interval, interact_options, stash_options, mlo_coords) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)', {
        buildingId,
        unitNumber,
        json.encode(buildingCoords),
        propertyName,
        interior,
        interiorType,
        price,
        rentInterval,
        json.encode(interactData),
        json.encode(stashData),
        mloCoords and json.encode(mloCoords) or nil,
    })

    TriggerClientEvent('qbx_properties:client:addProperty', -1, vec3(buildingCoords.x, buildingCoords.y, buildingCoords.z))

    return id
end

--- Delete a unit from a building
---@param propertyId number
---@return boolean
local function deleteUnit(propertyId)
    local property = MySQL.single.await('SELECT id, building_id, owner FROM properties WHERE id = ?', {propertyId})
    if not property then return false end
    if property.owner then return false end -- Cannot delete occupied unit

    MySQL.query.await('DELETE FROM properties WHERE id = ?', {propertyId})
    return true
end

--- Update building info
---@param buildingId number
---@param data table { name?: string, maxUnits?: number }
local function updateBuilding(buildingId, data)
    if data.name then
        MySQL.update('UPDATE property_buildings SET name = ? WHERE id = ?', {data.name, buildingId})
    end
    if data.max_units ~= nil then
        MySQL.update('UPDATE property_buildings SET max_units = ? WHERE id = ?', {data.max_units, buildingId})
    end
end

-- =============================================================================
-- Commands
-- =============================================================================

lib.addCommand('createbuilding', {
    help = 'Create a building at your current location',
}, function(source)
    local player = exports.qbx_core:GetPlayer(source)
    if not player then return end

    if player.PlayerData.job.name ~= 'realestate' and not IsPlayerAceAllowed(tostring(source), 'command.createbuilding') then
        exports.qbx_core:Notify(source, 'No permission', 'error')
        return
    end

    TriggerClientEvent('qbx_properties:client:createBuilding', source)
end)

lib.addCommand('createunit', {
    help = 'Create a unit inside an existing building',
    params = {
        { name = 'buildingId', type = 'number', help = 'Building ID' },
    }
}, function(source, args)
    local player = exports.qbx_core:GetPlayer(source)
    if not player then return end

    if player.PlayerData.job.name ~= 'realestate' and not IsPlayerAceAllowed(tostring(source), 'command.createunit') then
        exports.qbx_core:Notify(source, 'No permission', 'error')
        return
    end

    local building = getBuilding(args.buildingId)
    if not building then
        exports.qbx_core:Notify(source, 'Building not found', 'error')
        return
    end

    TriggerClientEvent('qbx_properties:client:createUnit', source, args.buildingId, building.name)
end)

lib.addCommand('deleteproperty', {
    help = 'Delete a property by ID',
    params = {
        { name = 'propertyId', type = 'number', help = 'Property ID' },
    }
}, function(source, args)
    TriggerServerEvent('qbx_properties:server:deleteProperty', args.propertyId)
end)

lib.addCommand('listbuildings', {
    help = 'List all buildings',
}, function(source)
    local player = exports.qbx_core:GetPlayer(source)
    if not player then return end

    if player.PlayerData.job.name ~= 'realestate' and not IsPlayerAceAllowed(tostring(source), 'command.listbuildings') then
        exports.qbx_core:Notify(source, 'No permission', 'error')
        return
    end

    local buildings = getAllBuildings()
    if #buildings == 0 then
        exports.qbx_core:Notify(source, 'No buildings found', 'info')
        return
    end

    for i = 1, #buildings do
        local occupancy = getBuildingOccupancy(buildings[i].id)
        exports.qbx_core:Notify(source, string.format('[%d] %s — %d/%d units occupied', buildings[i].id, buildings[i].name, occupancy.occupied, occupancy.total), 'info')
    end
end)

-- =============================================================================
-- Server Events & Callbacks
-- =============================================================================

RegisterNetEvent('qbx_properties:server:createBuilding', function(data)
    local playerSource = source --[[@as number]]
    local player = exports.qbx_core:GetPlayer(playerSource)
    if not player then return end

    if player.PlayerData.job.name ~= 'realestate' and not IsPlayerAceAllowed(tostring(playerSource), 'command.createbuilding') then return end

    local playerCoords = GetEntityCoords(GetPlayerPed(playerSource))
    if #(playerCoords - data.coords) > 10.0 then return end

    local buildingId = createBuilding(data.name, data.coords, data.maxUnits, player.PlayerData.citizenid)
    if not buildingId then
        exports.qbx_core:Notify(playerSource, 'Failed to create building', 'error')
        return
    end

    exports.qbx_core:Notify(playerSource, string.format('Created building: %s (ID: %d)', data.name, buildingId), 'success')

    logger.log({
        source = playerSource,
        event = 'qbx_properties:server:createBuilding',
        message = string.format('Player %s created building %s (id: %d)', player.PlayerData.citizenid, data.name, buildingId),
        webhook = config.discordWebhook
    })
end)

RegisterNetEvent('qbx_properties:server:createUnit', function(data)
    local playerSource = source --[[@as number]]
    local player = exports.qbx_core:GetPlayer(playerSource)
    if not player then return end

    if player.PlayerData.job.name ~= 'realestate' and not IsPlayerAceAllowed(tostring(playerSource), 'command.createunit') then return end

    local propertyId = addUnitToBuilding(
        data.buildingId,
        data.unitNumber,
        data.interior,
        data.interiorType or 'shell',
        data.price,
        data.rentInterval,
        data.mloCoords
    )

    if not propertyId then
        exports.qbx_core:Notify(playerSource, 'Failed to create unit (building full or not found)', 'error')
        return
    end

    exports.qbx_core:Notify(playerSource, string.format('Created unit %s (Property ID: %d)', data.unitNumber or 'auto', propertyId), 'success')

    logger.log({
        source = playerSource,
        event = 'qbx_properties:server:createUnit',
        message = string.format('Player %s created unit in building %d (property id: %d)', player.PlayerData.citizenid, data.buildingId, propertyId),
        webhook = config.discordWebhook
    })
end)

lib.callback.register('qbx_properties:callback:getBuildings', function()
    local buildings = getAllBuildings()
    for i = 1, #buildings do
        buildings[i].occupancy = getBuildingOccupancy(buildings[i].id)
        buildings[i].coords = json.decode(buildings[i].coords)
    end
    return buildings
end)

lib.callback.register('qbx_properties:callback:getBuildingUnits', function(_, buildingId)
    return getBuildingUnits(buildingId)
end)
