-- =============================================================================
-- Client-side Interaction Editor
-- Allows property owners to place interaction points using gizmo/freecam
-- =============================================================================

local dynamicInteractions = {} -- [id] = { type, label, coords, metadata, marker }
local isPlacingInteraction = false
local placementObject = nil
local placementType = nil

-- =============================================================================
-- Interaction Type Config
-- =============================================================================

local INTERACTION_TYPES = {
    stash = { label = 'Stash', model = `prop_box_ammo07a`, markerColor = { r = 0, g = 150, b = 255 } },
    wardrobe = { label = 'Wardrobe', model = `prop_cs_wardrobe`, markerColor = { r = 255, g = 100, b = 200 } },
    logout = { label = 'Logout', model = `prop_bed_02`, markerColor = { r = 100, g = 255, b = 100 } },
    garage = { label = 'Garage Access', model = `prop_parking_sign_2`, markerColor = { r = 255, g = 200, b = 0 } },
    storage = { label = 'Storage', model = `prop_box_ammo07a`, markerColor = { r = 200, g = 100, b = 0 } },
    safe = { label = 'Safe', model = `prop_ld_int_safe_01`, markerColor = { r = 200, g = 200, b = 200 } },
    crafting = { label = 'Crafting', model = `prop_tool_bench02`, markerColor = { r = 255, g = 150, b = 50 } },
    custom = { label = 'Custom', model = `prop_cs_tablet`, markerColor = { r = 255, g = 255, b = 255 } },
}

-- =============================================================================
-- Dynamic Interaction Rendering
-- =============================================================================

local function renderDynamicInteractions()
    CreateThread(function()
        while next(dynamicInteractions) do
            local sleep = 500
            local playerCoords = GetEntityCoords(cache.ped)
            for id, interaction in pairs(dynamicInteractions) do
                local dist = #(playerCoords - interaction.coords)
                if dist < 10.0 then
                    sleep = 0
                    local typeInfo = INTERACTION_TYPES[interaction.type] or INTERACTION_TYPES.custom
                    local color = typeInfo.markerColor

                    -- Draw small marker at interaction point
                    DrawMarker(2, interaction.coords.x, interaction.coords.y, interaction.coords.z + 0.5,
                        0.0, 0.0, 0.0, 0.0, 0.0, 0.0,
                        0.15, 0.15, 0.15,
                        color.r, color.g, color.b, 150,
                        true, false, 2, false, nil, nil, false)

                    if dist < 1.5 then
                        local label = interaction.label or typeInfo.label
                        qbx.drawText3d({ coords = interaction.coords, text = string.format('[E] - %s', label) })

                        if IsControlJustPressed(0, 38) then
                            -- Handle dynamic interaction
                            handleDynamicInteraction(interaction)
                        end
                    end
                end
            end
            Wait(sleep)
        end
    end)
end

--- Handle a dynamic interaction trigger
---@param interaction table
function handleDynamicInteraction(interaction)
    if interaction.type == 'stash' then
        TriggerServerEvent('qbx_properties:server:openStash')
    elseif interaction.type == 'wardrobe' then
        local success, _ = pcall(function()
            exports['illenium-appearance']:startPlayerCustomization(function(appearance)
                if appearance then
                    TriggerServerEvent("illenium-appearance:server:saveAppearance", appearance)
                end
            end, {
                components = true,
                props = true,
                enableExit = true,
            })
        end)
        if not success then
            lib.notify({ type = 'error', description = 'Clothing system not available' })
        end
    elseif interaction.type == 'logout' then
        DoScreenFadeOut(1000)
        while not IsScreenFadedOut() do Wait(0) end
        TriggerServerEvent('qbx_properties:server:logoutProperty')
    elseif interaction.type == 'crafting' then
        -- Trigger crafting menu if a crafting resource is available
        lib.notify({ type = 'info', description = 'Crafting station' })
    elseif interaction.type == 'custom' then
        if interaction.metadata and interaction.metadata.event then
            TriggerEvent(interaction.metadata.event, interaction.metadata.args)
        end
    end
end

-- =============================================================================
RegisterNetEvent('qbx_properties:client:addDynamicInteraction', function(data)
    dynamicInteractions[data.id] = {
        type = data.type,
        label = data.label,
        coords = vec3(data.coords.x, data.coords.y, data.coords.z),
        metadata = data.metadata,
    }

    -- Start render thread if this is the first interaction
    if lib.table.size and lib.table.size(dynamicInteractions) == 1 then
        renderDynamicInteractions()
    end
end)

RegisterNetEvent('qbx_properties:client:loadDynamicInteractions', function(list)
    dynamicInteractions = {}
    for i = 1, #list do
        local data = list[i]
        dynamicInteractions[data.id] = {
            type = data.type,
            label = data.label,
            coords = vec3(data.coords.x, data.coords.y, data.coords.z),
            metadata = data.metadata,
        }
    end
    if #list > 0 then
        renderDynamicInteractions()
    end
end)

RegisterNetEvent('qbx_properties:client:removeDynamicInteraction', function(interactionId)
    dynamicInteractions[interactionId] = nil
end)

RegisterNetEvent('qbx_properties:client:clearDynamicInteractions', function()
    dynamicInteractions = {}
end)

-- =============================================================================
-- Interaction Placement Editor
-- =============================================================================

local function startPlacementMode(interactionType)
    isPlacingInteraction = true
    placementType = interactionType

    local typeInfo = INTERACTION_TYPES[interactionType] or INTERACTION_TYPES.custom

    lib.requestModel(typeInfo.model, 5000)
    local camCoords = GetGameplayCamCoord()
    local camRot = GetGameplayCamRot(2)
    local forwardCoords = camCoords + vector3(-math.sin(math.rad(camRot.z)), math.cos(math.rad(camRot.z)), 0) * 2

    placementObject = CreateObjectNoOffset(typeInfo.model, forwardCoords.x, forwardCoords.y, forwardCoords.z, false, false, false)
    SetModelAsNoLongerNeeded(typeInfo.model)
    FreezeEntityPosition(placementObject, true)
    SetEntityCollision(placementObject, false, false)
    SetEntityAlpha(placementObject, 150, false)
    SetEntityDrawOutline(placementObject, true)

    lib.showTextUI('ENTER - Confirm Placement  \\n BACKSPACE - Cancel  \\n WASD - Move  \\n SCROLL - Height')

    CreateThread(function()
        while isPlacingInteraction do
            Wait(0)
            local hit, _, endCoords = lib.raycast.fromCamera(511, 4, 15.0)

            if hit and DoesEntityExist(placementObject) then
                SetEntityCoords(placementObject, endCoords.x, endCoords.y, endCoords.z, false, false, false, false)
                PlaceObjectOnGroundProperly(placementObject)
            end

            -- Confirm placement
            if IsControlJustPressed(0, 191) then -- ENTER
                if hit then
                    local objCoords = GetEntityCoords(placementObject)
                    local label = nil

                    -- Ask for label for custom interactions
                    if interactionType == 'custom' then
                        local input = lib.inputDialog('Custom Interaction', {
                            { type = 'input', label = 'Label', description = 'Display name for this interaction', required = true },
                            { type = 'input', label = 'Event (optional)', description = 'Client event to trigger' },
                        })
                        if input then
                            label = input[1]
                            local metadata = input[2] and { event = input[2] } or nil
                            TriggerServerEvent('qbx_properties:server:addInteraction', {
                                type = interactionType,
                                coords = { x = objCoords.x, y = objCoords.y, z = objCoords.z },
                                label = label,
                                metadata = metadata,
                            })
                        end
                    else
                        TriggerServerEvent('qbx_properties:server:addInteraction', {
                            type = interactionType,
                            coords = { x = objCoords.x, y = objCoords.y, z = objCoords.z },
                            label = label,
                        })
                    end

                    stopPlacementMode()
                else
                    lib.notify({ type = 'error', description = 'Invalid placement location' })
                end
            end

            -- Cancel
            if IsControlJustPressed(0, 202) then -- BACKSPACE
                stopPlacementMode()
            end
        end
    end)
end

function stopPlacementMode()
    isPlacingInteraction = false
    if DoesEntityExist(placementObject) then
        DeleteEntity(placementObject)
    end
    placementObject = nil
    placementType = nil
    lib.hideTextUI()
end

-- =============================================================================
-- Interaction Editor Menu
-- =============================================================================

function OpenInteractionEditor()
    -- Build options for adding interactions
    local addOptions = {}
    for typeKey, typeInfo in pairs(INTERACTION_TYPES) do
        addOptions[#addOptions + 1] = {
            title = string.format('Add %s', typeInfo.label),
            icon = 'plus',
            onSelect = function()
                startPlacementMode(typeKey)
            end
        }
    end

    -- Build options for existing interactions (to remove)
    local existingInteractions = lib.callback.await('qbx_properties:callback:getPropertyInteractions')
    local removeOptions = {}
    if existingInteractions then
        for _, interaction in ipairs(existingInteractions) do
            local typeInfo = INTERACTION_TYPES[interaction.type] or INTERACTION_TYPES.custom
            local coords = json.decode(interaction.coords)
            removeOptions[#removeOptions + 1] = {
                title = string.format('[%s] %s (%.1f, %.1f, %.1f)', interaction.type, interaction.label or typeInfo.label, coords.x, coords.y, coords.z),
                icon = 'trash',
                iconColor = '#ff4444',
                onSelect = function()
                    local alert = lib.alertDialog({
                        header = 'Remove Interaction',
                        content = string.format('Remove this %s interaction point?', typeInfo.label),
                        centered = true,
                        cancel = true,
                    })
                    if alert == 'confirm' then
                        TriggerServerEvent('qbx_properties:server:removeInteraction', interaction.id)
                    end
                end
            }
        end
    end

    local options = {
        {
            title = 'Add Interaction Point',
            icon = 'plus-circle',
            arrow = true,
            description = 'Place a new interaction point',
            menu = 'qbx_properties_addInteraction',
        }
    }

    if #removeOptions > 0 then
        options[#options + 1] = {
            title = 'Remove Interaction Point',
            icon = 'minus-circle',
            arrow = true,
            description = string.format('%d existing points', #removeOptions),
            menu = 'qbx_properties_removeInteraction',
        }
    end

    lib.registerContext({
        id = 'qbx_properties_addInteraction',
        title = 'Add Interaction',
        menu = 'qbx_properties_interactionEditor',
        options = addOptions,
    })

    if #removeOptions > 0 then
        lib.registerContext({
            id = 'qbx_properties_removeInteraction',
            title = 'Remove Interaction',
            menu = 'qbx_properties_interactionEditor',
            options = removeOptions,
        })
    end

    lib.registerContext({
        id = 'qbx_properties_interactionEditor',
        title = 'Manage Interactions',
        menu = 'qbx_properties_manageMenu',
        options = options,
    })
    lib.showContext('qbx_properties_interactionEditor')
end
