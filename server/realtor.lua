local config = require 'config.server'
local sharedConfig = require 'config.shared'
local logger = require '@qbx_core.modules.logger'

-- =============================================================================
-- Realtor Commands
-- =============================================================================

lib.addCommand('createproperty', {
    help = 'Create a property at your current location',
}, function(source)
    local player = exports.qbx_core:GetPlayer(source)
    if not player then return end

    if player.PlayerData.job.name ~= 'realestate' and not IsPlayerAceAllowed(tostring(source), 'command.createproperty') then
        exports.qbx_core:Notify(source, 'Not a realtor', 'error')
        return
    end

    TriggerClientEvent('qbx_properties:client:createProperty', source)
end)

lib.addCommand('managebuildings', {
    help = 'Open the building management menu',
}, function(source)
    local player = exports.qbx_core:GetPlayer(source)
    if not player then return end

    if player.PlayerData.job.name ~= 'realestate' and not IsPlayerAceAllowed(tostring(source), 'command.managebuildings') then
        exports.qbx_core:Notify(source, 'Not a realtor', 'error')
        return
    end

    TriggerClientEvent('qbx_properties:client:manageBuildingsMenu', source)
end)

-- =============================================================================
-- Property Creation (Enhanced)
-- =============================================================================

RegisterNetEvent('qbx_properties:server:createProperty', function(interiorIndex, data, propertyCoords, garageCoords, interiorType, mloCoords)
    local playerSource = source --[[@as number]]
    local player = exports.qbx_core:GetPlayer(playerSource)
    if not player then return end
    local playerCoords2 = GetEntityCoords(GetPlayerPed(playerSource))

    if player.PlayerData.job.name ~= 'realestate' and not IsPlayerAceAllowed(tostring(playerSource), 'command.createproperty') then return end
    if not garageCoords and #(playerCoords2 - propertyCoords) > 5.0 then return end
    if garageCoords and #(playerCoords2 - garageCoords.xyz) > 5.0 then return end

    -- Determine interior type
    interiorType = interiorType or 'shell'
    if interiorType ~= 'mlo' then
        -- Validate interior exists in config for shell/ipl
        if not sharedConfig.interiors[interiorIndex] and not sharedConfig.interiors[tonumber(interiorIndex)] then
            exports.qbx_core:Notify(playerSource, 'Invalid interior selection', 'error')
            return
        end
    end

    -- Build interact data from config (for shell and IPL)
    local interactData = {}
    local stashData = {}

    local interiorConfig = sharedConfig.interiors[interiorIndex] or sharedConfig.interiors[tonumber(interiorIndex)]
    if interiorConfig then
        if interiorConfig.logout then
            interactData[#interactData + 1] = { type = 'logout', coords = interiorConfig.logout }
        end
        if interiorConfig.clothing then
            interactData[#interactData + 1] = { type = 'clothing', coords = interiorConfig.clothing }
        end
        if interiorConfig.exit then
            interactData[#interactData + 1] = { type = 'exit', coords = interiorConfig.exit }
        end
        if interiorConfig.stash then
            stashData[#stashData + 1] = {
                coords = interiorConfig.stash,
                slots = config.apartmentStash.slots,
                maxWeight = config.apartmentStash.maxWeight,
            }
        end
    elseif interiorType == 'mlo' then
        -- For MLO, create minimal interact data from mloCoords
        if mloCoords and mloCoords.exit then
            interactData[#interactData + 1] = { type = 'exit', coords = mloCoords.exit }
        end
        stashData[#stashData + 1] = {
            coords = mloCoords and mloCoords.exit or propertyCoords,
            slots = config.apartmentStash.slots,
            maxWeight = config.apartmentStash.maxWeight,
        }
    end

    local result = MySQL.single.await('SELECT id FROM properties ORDER BY id DESC', {})
    local propertyNumber = result?.id or 0
    local propertyName = string.format('%s %s', data[1], propertyNumber)

    local id = MySQL.insert.await('INSERT INTO `properties` (`coords`, `property_name`, `price`, `interior`, `interior_type`, `interact_options`, `stash_options`, `rent_interval`, `garage`, `mlo_coords`) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)', {
        json.encode(propertyCoords),
        propertyName,
        data[2],
        interiorIndex,
        interiorType,
        json.encode(interactData),
        json.encode(stashData),
        data[3],
        garageCoords and json.encode(garageCoords) or nil,
        mloCoords and json.encode(mloCoords) or nil,
    })

    -- If garage was placed, also insert into property_garages table
    if garageCoords and id then
        MySQL.insert('INSERT INTO property_garages (property_id, label, coords, heading, vehicle_type) VALUES (?, ?, ?, ?, ?)', {
            id,
            propertyName,
            json.encode({ x = garageCoords.x, y = garageCoords.y, z = garageCoords.z }),
            garageCoords.w or 0.0,
            'car',
        })
    end

    TriggerClientEvent('qbx_properties:client:addProperty', -1, propertyCoords)

    exports.qbx_core:Notify(playerSource, string.format('Created property: %s (ID: %d)', propertyName, id or 0), 'success')

    logger.log({
        source = playerSource,
        event = 'qbx_properties:server:createProperty',
        message = string.format('Player %s created property %s (type: %s)', player.PlayerData.citizenid, propertyName, interiorType),
        webhook = config.discordWebhook
    })
end)

-- =============================================================================
-- Garage CRUD Events
-- =============================================================================

RegisterNetEvent('qbx_properties:server:addPropertyGarage', function(data)
    local playerSource = source --[[@as number]]
    local player = exports.qbx_core:GetPlayer(playerSource)
    if not player then return end

    if not enteredProperty or not enteredProperty[playerSource] then
        exports.qbx_core:Notify(playerSource, 'You must be inside a property.', 'error')
        return
    end

    local propertyId = enteredProperty[playerSource]
    local property = MySQL.single.await('SELECT owner FROM properties WHERE id = ?', {propertyId})
    if not property or property.owner ~= player.PlayerData.citizenid then
        exports.qbx_core:Notify(playerSource, 'You must be the property owner.', 'error')
        return
    end

    local id = MySQL.insert.await('INSERT INTO property_garages (property_id, label, coords, heading, vehicle_type) VALUES (?, ?, ?, ?, ?)', {
        propertyId,
        data.label,
        json.encode(data.coords),
        data.heading,
        data.vehicleType or 'car',
    })

    if id then
        exports.qbx_core:Notify(playerSource, string.format('Garage "%s" created.', data.label), 'success')
        -- Re-register garages
        if RegisterPropertyGarages then
            RegisterPropertyGarages(propertyId)
        end
    end
end)

RegisterNetEvent('qbx_properties:server:removePropertyGarage', function(garageId)
    local playerSource = source --[[@as number]]
    local player = exports.qbx_core:GetPlayer(playerSource)
    if not player then return end

    if not enteredProperty or not enteredProperty[playerSource] then return end
    local propertyId = enteredProperty[playerSource]

    local property = MySQL.single.await('SELECT owner FROM properties WHERE id = ?', {propertyId})
    if not property or property.owner ~= player.PlayerData.citizenid then return end

    -- Verify garage belongs to this property
    local garage = MySQL.single.await('SELECT property_id FROM property_garages WHERE id = ?', {garageId})
    if not garage or garage.property_id ~= propertyId then return end

    MySQL.query.await('DELETE FROM property_garages WHERE id = ?', {garageId})
    exports.qbx_core:Notify(playerSource, 'Garage removed.', 'success')
end)

lib.callback.register('qbx_properties:callback:getPropertyGarages', function(source)
    if not enteredProperty or not enteredProperty[source] then return {} end
    local propertyId = enteredProperty[source]
    return MySQL.query.await('SELECT * FROM property_garages WHERE property_id = ?', {propertyId}) or {}
end)

-- =============================================================================
-- Utility Callback
-- =============================================================================

lib.callback.register('qbx_properties:callback:getCurrentPropertyId', function(source)
    if not enteredProperty then return nil end
    return enteredProperty[source]
end)