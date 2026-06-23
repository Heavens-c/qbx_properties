local sharedConfig = require 'config.shared'
local values = {}
for k in pairs(sharedConfig.interiors) do
    values[#values + 1] = k
end

local car = 0
local shell = 0
local playerCoords = vec3(0, 0, 0)
local garageCoords = nil
local garageHeading = 0.0
local isPreviewing = false

local function showText()
    lib.showTextUI('BACKSPACE - Exit  \\n ARROW LEFT - Turn left  \\n ARROW RIGHT - Turn right  \\n ENTER - Confirm Placement')
end

local function spawnCar()
    local model = lib.requestModel('sultanrs', 2500)
    car = CreateVehicle(model, 0.0, 0.0, 0.0, 0.0, false, false)
    SetEntityCompletelyDisableCollision(car, false, false)
    SetModelAsNoLongerNeeded(model)
end

local function previewProperty(propertyIndex)
    if DoesEntityExist(shell) then DeleteEntity(shell) end
    if type(propertyIndex) == 'number' then
        lib.requestModel(propertyIndex, 5000)
        shell = CreateObject(propertyIndex, playerCoords.x, playerCoords.y, playerCoords.z - sharedConfig.shellUndergroundOffset, false, false, false)
        FreezeEntityPosition(shell, true)
        SetModelAsNoLongerNeeded(propertyIndex)
        local teleportCoords = CalculateOffsetCoords(playerCoords, sharedConfig.interiors[propertyIndex].exit)
        SetEntityCoords(cache.ped, teleportCoords.x, teleportCoords.y, teleportCoords.z, false, false, false, false)
    else
        local teleportCoords = sharedConfig.interiors[propertyIndex].exit
        SetEntityCoords(cache.ped, teleportCoords.x, teleportCoords.y, teleportCoords.z, false, false, false, false)
    end
end

local function stopPreview()
    isPreviewing = false
    if DoesEntityExist(shell) then DeleteEntity(shell) end
    SetEntityCoords(cache.ped, playerCoords.x, playerCoords.y, playerCoords.z, false, false, false, false)
    local players = GetActivePlayers()
    for i = 1, #players do
        if players[i] ~= cache.playerId then
            NetworkConcealPlayer(players[i], false, false)
        end
    end
end

local function addGaragePoint()
    local isAddingGarage = true
    garageCoords = nil

    showText()
    spawnCar()

    while isAddingGarage do
        Wait(0)

        local hit, _, endCoords = lib.raycast.fromCamera(511, 4, 25.0)

        if not hit then
            SetEntityCoords(car, 0.0, 0.0, 0.0, false, false, false, false)
        else
            SetEntityCoords(car, endCoords.x, endCoords.y, endCoords.z + 1.0, false, false, false, false)
            SetVehicleOnGroundProperly(car)
        end

        if IsControlJustPressed(0, 202) then
            if DoesEntityExist(car) then
                DeleteEntity(car)
            end
            isAddingGarage = false
        end

        if IsControlPressed(0, 190) then
            garageHeading = (garageHeading + 2.5) % 360.0
            SetEntityHeading(car, garageHeading)
            Wait(100)
        end

        if IsControlPressed(0, 189) then
            garageHeading = (garageHeading - 2.5) % 360.0
            SetEntityHeading(car, garageHeading)
            Wait(100)
        end

        if IsControlJustPressed(0, 18) then
            if hit then
                garageCoords = endCoords
                garageHeading = GetEntityHeading(car)
                if DoesEntityExist(car) then
                    DeleteEntity(car)
                end
                isAddingGarage = false
            else
                lib.notify({type = 'error', title = 'Error', description = 'Invalid garage location.'})
            end
        end

        SetEntityHeading(car, garageHeading) -- Prevent the car from rotating
    end

    lib.hideTextUI()
end

-- =============================================================================
-- Interior Preview Menu (existing + MLO support)
-- =============================================================================

lib.registerMenu({
    id = 'qbx_properties_realtor_menu',
    title = locale('menu.interior_preview'),
    position = 'top-right',
    onSideScroll = function(_, scrollIndex, args)
        previewProperty(args[scrollIndex])
    end,
    onClose = function()
        stopPreview()
    end,
    options = {
        { label = 'Interiors', values = values, args = values, icon = 'house' },
    }
}, function(_, scrollIndex, args)
    stopPreview()
    local input = lib.inputDialog('Realestate Creator', {
        {type = 'input', label = locale('alert.property_name'), description = locale('alert.property_name_description'), required = true, min = 4, max = 32, icon = 'home'},
        {type = 'number', label = locale('alert.price'), description = locale('alert.price_description'), icon = 'dollar-sign', required = true, min = 1},
        {type = 'number', label = locale('alert.rent_interval'), description = locale('alert.rent_interval_description'), icon = 'clock', min = 1, max = 24, step = 1},
        {type = 'checkbox', label = locale('alert.add_garage')},
        {type = 'select', label = 'Interior Type', options = {
            { value = 'shell', label = 'Shell (Instanced)' },
            { value = 'ipl', label = 'IPL (GTA Interior)' },
            { value = 'mlo', label = 'MLO (Custom Interior)' },
        }},
    })
    if not input then return end

    local garageData = nil
    
    if input[4] then
        addGaragePoint()
        if garageCoords then
            garageData = vec4(garageCoords.x, garageCoords.y, garageCoords.z + 1.0, garageHeading)
        end
    end

    local interiorType = input[5] or 'shell'

    -- For MLO properties, ask for interior coords
    local mloCoords = nil
    if interiorType == 'mlo' then
        local mloInput = lib.inputDialog('MLO Interior Coordinates', {
            { type = 'number', label = 'Interior X', description = 'X coordinate inside the MLO', required = true, icon = 'location-dot' },
            { type = 'number', label = 'Interior Y', description = 'Y coordinate inside the MLO', icon = 'location-dot' },
            { type = 'number', label = 'Interior Z', description = 'Z coordinate inside the MLO', icon = 'location-dot' },
            { type = 'number', label = 'Heading', description = 'Heading direction (0-360)', icon = 'compass', min = 0, max = 360 },
        })
        if mloInput then
            mloCoords = {
                exit = { x = mloInput[1], y = mloInput[2], z = mloInput[3], w = mloInput[4] or 0.0 }
            }
        end
    end

    TriggerServerEvent('qbx_properties:server:createProperty', args[scrollIndex], input, playerCoords, garageData, interiorType, mloCoords)
end)

RegisterNetEvent('qbx_properties:client:createProperty', function()
    playerCoords = GetEntityCoords(cache.ped)
    garageCoords = nil
    isPreviewing = true
    previewProperty(values[1])
    lib.showMenu('qbx_properties_realtor_menu')
    while isPreviewing do
        local players = GetActivePlayers()
        for i = 1, #players do
            if players[i] ~= cache.playerId then
                NetworkConcealPlayer(players[i], true, false)
            end
        end
        Wait(3000)
    end
end)

-- =============================================================================
-- Building Creation Flow
-- =============================================================================

RegisterNetEvent('qbx_properties:client:createBuilding', function()
    local input = lib.inputDialog('Create Building', {
        { type = 'input', label = 'Building Name', description = 'Name for this apartment building', required = true, min = 3, max = 64, icon = 'building' },
        { type = 'number', label = 'Max Units', description = 'Maximum number of units (leave blank for unlimited)', icon = 'hashtag', min = 1 },
    })
    if not input then return end

    local coords = GetEntityCoords(cache.ped)
    TriggerServerEvent('qbx_properties:server:createBuilding', {
        name = input[1],
        coords = vec3(coords.x, coords.y, coords.z),
        maxUnits = input[2],
    })
end)

-- =============================================================================
-- Unit Creation Flow (within a building)
-- =============================================================================

RegisterNetEvent('qbx_properties:client:createUnit', function(buildingId, buildingName)
    local interiorOptions = {}
    for k, _ in pairs(sharedConfig.interiors) do
        interiorOptions[#interiorOptions + 1] = { value = tostring(k), label = tostring(k) }
    end

    local input = lib.inputDialog(string.format('Create Unit in %s', buildingName), {
        { type = 'input', label = 'Unit Number', description = 'e.g. 101, 202, A1 (auto-assigned if blank)', icon = 'hashtag' },
        { type = 'select', label = 'Interior', options = interiorOptions, required = true },
        { type = 'select', label = 'Interior Type', options = {
            { value = 'shell', label = 'Shell (Instanced)' },
            { value = 'ipl', label = 'IPL (GTA Interior)' },
            { value = 'mlo', label = 'MLO (Custom Interior)' },
        }, required = true },
        { type = 'number', label = 'Price', description = 'Purchase price or rent amount', required = true, min = 1, icon = 'dollar-sign' },
        { type = 'number', label = 'Rent Interval (hours)', description = 'Leave blank if not rentable', icon = 'clock', min = 1, max = 720 },
    })
    if not input then return end

    local mloCoords = nil
    if input[3] == 'mlo' then
        local mloInput = lib.inputDialog('MLO Interior Coordinates', {
            { type = 'number', label = 'Interior X', required = true },
            { type = 'number', label = 'Interior Y' },
            { type = 'number', label = 'Interior Z' },
            { type = 'number', label = 'Heading (0-360)', min = 0, max = 360 },
        })
        if mloInput then
            mloCoords = {
                exit = { x = mloInput[1], y = mloInput[2], z = mloInput[3], w = mloInput[4] or 0.0 }
            }
        end
    end

    TriggerServerEvent('qbx_properties:server:createUnit', {
        buildingId = buildingId,
        unitNumber = input[1] and #input[1] > 0 and input[1] or nil,
        interior = input[2],
        interiorType = input[3],
        price = input[4],
        rentInterval = input[5],
        mloCoords = mloCoords,
    })
end)

-- =============================================================================
-- Building Management Menu (for realtors)
-- =============================================================================

RegisterNetEvent('qbx_properties:client:manageBuildingsMenu', function()
    local buildings = lib.callback.await('qbx_properties:callback:getBuildings')
    if not buildings or #buildings == 0 then
        lib.notify({ type = 'info', description = 'No buildings found. Use /createbuilding first.' })
        return
    end

    local options = {}
    for _, building in ipairs(buildings) do
        options[#options + 1] = {
            title = building.name,
            icon = 'building',
            description = string.format('Units: %d/%s | Occupied: %d',
                building.occupancy.total,
                building.max_units and tostring(building.max_units) or '∞',
                building.occupancy.occupied),
            arrow = true,
            onSelect = function()
                -- Show units in this building
                local units = lib.callback.await('qbx_properties:callback:getBuildingUnits', false, building.id)
                local unitOptions = {
                    {
                        title = 'Add New Unit',
                        icon = 'plus',
                        onSelect = function()
                            TriggerEvent('qbx_properties:client:createUnit', building.id, building.name)
                        end
                    }
                }
                if units then
                    for _, unit in ipairs(units) do
                        local status = unit.owner and '🔒 Occupied' or '✅ Vacant'
                        unitOptions[#unitOptions + 1] = {
                            title = string.format('%s — %s', unit.property_name, status),
                            icon = 'home',
                            description = string.format('$%s | %s', unit.price, unit.interior_type or 'shell'),
                        }
                    end
                end
                lib.registerContext({
                    id = 'qbx_properties_buildingUnitsManage',
                    title = building.name,
                    menu = 'qbx_properties_buildingsMenu',
                    options = unitOptions,
                })
                lib.showContext('qbx_properties_buildingUnitsManage')
            end
        }
    end

    lib.registerContext({
        id = 'qbx_properties_buildingsMenu',
        title = 'Building Management',
        options = options,
    })
    lib.showContext('qbx_properties_buildingsMenu')
end)
