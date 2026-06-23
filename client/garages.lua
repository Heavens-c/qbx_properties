-- =============================================================================
-- Client-side Garage Management UI
-- Allows property owners to create, edit, and delete garages
-- =============================================================================

local isPlacingGarage = false
local garagePreviewCar = nil
local garageHeading = 0.0
local garageCoords = nil

-- =============================================================================
-- Garage Placement (Reused from realtor.lua concept)
-- =============================================================================

local function spawnPreviewCar()
    local model = lib.requestModel('sultanrs', 2500)
    garagePreviewCar = CreateVehicle(model, 0.0, 0.0, 0.0, 0.0, false, false)
    SetEntityCompletelyDisableCollision(garagePreviewCar, false, false)
    SetEntityAlpha(garagePreviewCar, 150, false)
    SetModelAsNoLongerNeeded(model)
end

local function cleanupPreviewCar()
    if DoesEntityExist(garagePreviewCar) then
        DeleteEntity(garagePreviewCar)
    end
    garagePreviewCar = nil
end

local function startGaragePlacement(callback)
    isPlacingGarage = true
    garageCoords = nil
    garageHeading = 0.0

    spawnPreviewCar()
    lib.showTextUI('BACKSPACE - Cancel  \\n ARROW LEFT - Turn left  \\n ARROW RIGHT - Turn right  \\n ENTER - Confirm Placement')

    CreateThread(function()
        while isPlacingGarage do
            Wait(0)

            local hit, _, endCoords = lib.raycast.fromCamera(511, 4, 25.0)

            if not hit then
                SetEntityCoords(garagePreviewCar, 0.0, 0.0, 0.0, false, false, false, false)
            else
                SetEntityCoords(garagePreviewCar, endCoords.x, endCoords.y, endCoords.z + 1.0, false, false, false, false)
                SetVehicleOnGroundProperly(garagePreviewCar)
            end

            -- Cancel
            if IsControlJustPressed(0, 202) then
                cleanupPreviewCar()
                isPlacingGarage = false
                lib.hideTextUI()
                if callback then callback(nil) end
                return
            end

            -- Rotate left
            if IsControlPressed(0, 190) then
                garageHeading = (garageHeading + 2.5) % 360.0
                SetEntityHeading(garagePreviewCar, garageHeading)
                Wait(100)
            end

            -- Rotate right
            if IsControlPressed(0, 189) then
                garageHeading = (garageHeading - 2.5) % 360.0
                SetEntityHeading(garagePreviewCar, garageHeading)
                Wait(100)
            end

            -- Confirm
            if IsControlJustPressed(0, 18) then -- ENTER
                if hit then
                    garageCoords = endCoords
                    garageHeading = GetEntityHeading(garagePreviewCar)
                    cleanupPreviewCar()
                    isPlacingGarage = false
                    lib.hideTextUI()
                    if callback then callback(garageCoords, garageHeading) end
                    return
                else
                    lib.notify({ type = 'error', description = 'Invalid garage location' })
                end
            end

            SetEntityHeading(garagePreviewCar, garageHeading)
        end
    end)
end

-- =============================================================================
-- Garage Management Menu
-- =============================================================================

function OpenGarageManager()
    local options = {
        {
            title = 'Create Garage',
            icon = 'plus',
            description = 'Place a new garage spawn point',
            onSelect = function()
                local input = lib.inputDialog('Create Garage', {
                    { type = 'input', label = 'Garage Name', description = 'Label for this garage', required = true },
                    { type = 'select', label = 'Vehicle Type', options = {
                        { value = 'car', label = 'Cars' },
                        { value = 'bike', label = 'Motorcycles' },
                        { value = 'boat', label = 'Boats' },
                        { value = 'aircraft', label = 'Aircraft' },
                    }, required = true },
                })
                if not input then return end

                startGaragePlacement(function(coords, heading)
                    if not coords then return end

                    TriggerServerEvent('qbx_properties:server:addPropertyGarage', {
                        label = input[1],
                        coords = { x = coords.x, y = coords.y, z = coords.z },
                        heading = heading,
                        vehicleType = input[2],
                    })
                end)
            end
        },
    }

    -- Load existing garages
    local garages = lib.callback.await('qbx_properties:callback:getPropertyGarages')
    if garages then
        for _, garage in ipairs(garages) do
            local coords = type(garage.coords) == 'string' and json.decode(garage.coords) or garage.coords
            options[#options + 1] = {
                title = garage.label or 'Unnamed Garage',
                icon = 'car',
                description = string.format('Type: %s | (%.0f, %.0f, %.0f)', garage.vehicle_type or 'car', coords.x, coords.y, coords.z),
                arrow = true,
                onSelect = function()
                    local alert = lib.alertDialog({
                        header = string.format('Manage: %s', garage.label or 'Garage'),
                        content = 'What would you like to do?',
                        centered = true,
                        cancel = true,
                        labels = { confirm = 'Delete', cancel = 'Cancel' },
                    })
                    if alert == 'confirm' then
                        TriggerServerEvent('qbx_properties:server:removePropertyGarage', garage.id)
                        Wait(500)
                        OpenGarageManager() -- Refresh
                    end
                end
            }
        end
    end

    lib.registerContext({
        id = 'qbx_properties_garageManager',
        title = 'Manage Garages',
        menu = 'qbx_properties_manageMenu',
        options = options,
    })
    lib.showContext('qbx_properties_garageManager')
end

-- End of Garage Management
