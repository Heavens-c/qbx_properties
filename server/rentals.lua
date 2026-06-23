local config = require 'config.server'
local logger = require '@qbx_core.modules.logger'

-- =============================================================================
-- Rental System (Enhanced)
-- =============================================================================

local activeRentals = {} -- [rentalId] = thread handle info

--- Get active rental for a property
---@param propertyId number
---@return table|nil
local function getActiveRental(propertyId)
    return MySQL.single.await('SELECT * FROM property_rentals WHERE property_id = ? AND status IN ("active", "grace") ORDER BY id DESC LIMIT 1', {propertyId})
end

--- Get all active rentals
---@return table
local function getAllActiveRentals()
    return MySQL.query.await('SELECT * FROM property_rentals WHERE status IN ("active", "grace")') or {}
end

--- Create a rental record
---@param propertyId number
---@param tenantCitizenId string
---@param amount number
---@param rentType string 'daily'|'weekly'|'monthly'|'custom'
---@param intervalHours number
---@param gracePeriodHours? number
---@return number|nil rentalId
local function createRental(propertyId, tenantCitizenId, amount, rentType, intervalHours, gracePeriodHours)
    gracePeriodHours = gracePeriodHours or (config.rentalDefaults and config.rentalDefaults.gracePeriodHours or 24)

    local nextPayment = os.date('!%Y-%m-%d %H:%M:%S', os.time() + (intervalHours * 3600))

    local rentalId = MySQL.insert.await(
        'INSERT INTO property_rentals (property_id, tenant_citizenid, rent_amount, rent_type, rent_interval_hours, grace_period_hours, next_payment, status) VALUES (?, ?, ?, ?, ?, ?, ?, ?)',
        { propertyId, tenantCitizenId, amount, rentType, intervalHours, gracePeriodHours, nextPayment, 'active' }
    )
    return rentalId
end

--- Record a payment
---@param rentalId number
---@param amount number
---@param method string 'cash'|'bank'
---@param status string 'success'|'failed'
local function recordPayment(rentalId, amount, method, status)
    MySQL.insert('INSERT INTO property_rental_payments (rental_id, amount, payment_method, status) VALUES (?, ?, ?, ?)', {
        rentalId, amount, method, status
    })
end

--- Process a single rent payment
---@param rental table
---@return boolean success
local function processRentPayment(rental)
    local player = exports.qbx_core:GetPlayerByCitizenId(rental.tenant_citizenid)
    local property = MySQL.single.await('SELECT property_name FROM properties WHERE id = ?', {rental.property_id})
    local propertyName = property and property.property_name or ('Property #' .. rental.property_id)

    if player then
        -- Online player — try bank first, then cash
        local paid = player.Functions.RemoveMoney('bank', rental.rent_amount, string.format('Rent for %s', propertyName))
        if not paid then
            paid = player.Functions.RemoveMoney('cash', rental.rent_amount, string.format('Rent for %s', propertyName))
            if paid then
                recordPayment(rental.id, rental.rent_amount, 'cash', 'success')
            end
        else
            recordPayment(rental.id, rental.rent_amount, 'bank', 'success')
        end

        if paid then
            exports.qbx_core:Notify(player.PlayerData.source, string.format('Rent payment of $%d for %s processed.', rental.rent_amount, propertyName), 'success')
        else
            exports.qbx_core:Notify(player.PlayerData.source, string.format('Failed to pay rent of $%d for %s!', rental.rent_amount, propertyName), 'error')
            recordPayment(rental.id, rental.rent_amount, 'bank', 'failed')
        end
        return paid
    else
        -- Offline player — deduct from bank
        local offlinePlayer = exports.qbx_core:GetOfflinePlayer(rental.tenant_citizenid)
        if not offlinePlayer then return false end

        if offlinePlayer.PlayerData.money.bank >= rental.rent_amount then
            offlinePlayer.PlayerData.money.bank = offlinePlayer.PlayerData.money.bank - rental.rent_amount
            exports.qbx_core:SaveOffline(offlinePlayer.PlayerData)
            recordPayment(rental.id, rental.rent_amount, 'bank', 'success')
            return true
        else
            recordPayment(rental.id, rental.rent_amount, 'bank', 'failed')
            return false
        end
    end
end

--- Evict a tenant from a property
---@param propertyId number
---@param rentalId number
local function evictTenant(propertyId, rentalId)
    -- Update rental status
    MySQL.update('UPDATE property_rentals SET status = ? WHERE id = ?', {'evicted', rentalId})

    -- Clear ownership and keys
    MySQL.update.await('UPDATE properties SET owner = ?, keyholders = JSON_OBJECT() WHERE id = ?', {nil, propertyId})

    -- Invalidate cache if the function exists
    if invalidateProperty then
        invalidateProperty(propertyId)
    end

    -- Evict all players inside
    if insideProperty and insideProperty[propertyId] then
        for j = #insideProperty[propertyId], 1, -1 do
            if exitProperty then
                exitProperty(insideProperty[propertyId][j])
            end
        end
    end

    local property = MySQL.single.await('SELECT property_name FROM properties WHERE id = ?', {propertyId})
    local propertyName = property and property.property_name or ('Property #' .. propertyId)

    -- Notify the tenant if online
    local tenant = exports.qbx_core:GetPlayerByCitizenId(
        MySQL.scalar.await('SELECT tenant_citizenid FROM property_rentals WHERE id = ?', {rentalId})
    )
    if tenant then
        exports.qbx_core:Notify(tenant.PlayerData.source, string.format('You have been evicted from %s due to unpaid rent.', propertyName), 'error')
    end

    print(string.format('[qbx_properties] Tenant evicted from property %d (rental %d)', propertyId, rentalId))
end

--- Start the rent billing thread for a rental
---@param rentalId number
local function startRentalThread(rentalId)
    if activeRentals[rentalId] then return end -- Already running

    activeRentals[rentalId] = true

    CreateThread(function()
        while activeRentals[rentalId] do
            local rental = MySQL.single.await('SELECT * FROM property_rentals WHERE id = ? AND status IN ("active", "grace")', {rentalId})
            if not rental then
                activeRentals[rentalId] = nil
                break
            end

            -- Calculate wait time until next payment
            local nextPaymentTime = rental.next_payment
            local now = os.time()

            -- Parse next_payment timestamp
            local year, month, day, hour, min, sec = nextPaymentTime:match('(%d+)-(%d+)-(%d+) (%d+):(%d+):(%d+)')
            local nextTs = os.time({ year = tonumber(year), month = tonumber(month), day = tonumber(day), hour = tonumber(hour), min = tonumber(min), sec = tonumber(sec) })

            local waitMs = math.max((nextTs - now) * 1000, 60000) -- Minimum 1 minute
            Wait(waitMs)

            -- Re-fetch rental to check if still active
            rental = MySQL.single.await('SELECT * FROM property_rentals WHERE id = ? AND status IN ("active", "grace")', {rentalId})
            if not rental then
                activeRentals[rentalId] = nil
                break
            end

            -- Attempt payment
            local success = processRentPayment(rental)

            if success then
                -- Reset to active, schedule next payment
                local nextPayment = os.date('!%Y-%m-%d %H:%M:%S', os.time() + (rental.rent_interval_hours * 3600))
                MySQL.update('UPDATE property_rentals SET status = ?, next_payment = ?, missed_payments = 0 WHERE id = ?', {'active', nextPayment, rentalId})
            else
                -- Payment failed
                local missedPayments = (rental.missed_payments or 0) + 1
                MySQL.update('UPDATE property_rentals SET missed_payments = ? WHERE id = ?', {missedPayments, rentalId})

                if rental.status == 'grace' then
                    -- Already in grace period and failed again — evict
                    evictTenant(rental.property_id, rentalId)
                    activeRentals[rentalId] = nil
                    break
                else
                    -- Enter grace period
                    local graceEnd = os.date('!%Y-%m-%d %H:%M:%S', os.time() + (rental.grace_period_hours * 3600))
                    MySQL.update('UPDATE property_rentals SET status = ?, next_payment = ? WHERE id = ?', {'grace', graceEnd, rentalId})

                    -- Notify tenant
                    local tenant = exports.qbx_core:GetPlayerByCitizenId(rental.tenant_citizenid)
                    local property = MySQL.single.await('SELECT property_name FROM properties WHERE id = ?', {rental.property_id})
                    if tenant and property then
                        exports.qbx_core:Notify(tenant.PlayerData.source,
                            string.format('RENT WARNING: Payment failed for %s. You have %dh to pay or be evicted!',
                                property.property_name, rental.grace_period_hours), 'error')
                    end
                end
            end
        end
    end)
end

--- Stop a rental thread
---@param rentalId number
local function stopRentalThread(rentalId)
    activeRentals[rentalId] = nil
end

--- Cancel a rental (voluntary)
---@param rentalId number
local function cancelRental(rentalId)
    local rental = MySQL.single.await('SELECT * FROM property_rentals WHERE id = ?', {rentalId})
    if not rental then return false end

    MySQL.update('UPDATE property_rentals SET status = ? WHERE id = ?', {'cancelled', rentalId})
    MySQL.update.await('UPDATE properties SET owner = ?, keyholders = JSON_OBJECT() WHERE id = ?', {nil, rental.property_id})
    stopRentalThread(rentalId)

    if invalidateProperty then
        invalidateProperty(rental.property_id)
    end

    return true
end

-- =============================================================================
-- Enhanced Rent Event (replaces simple rent in property.lua for new rentals)
-- =============================================================================

RegisterNetEvent('qbx_properties:server:rentPropertyEnhanced', function(propertyId, rentType)
    local playerSource = source --[[@as number]]
    local player = exports.qbx_core:GetPlayer(playerSource)
    if not player then return end

    local playerCoords = GetEntityCoords(GetPlayerPed(playerSource))
    local property = MySQL.single.await('SELECT * FROM properties WHERE id = ?', {propertyId})
    if not property then return end

    local propertyCoords = json.decode(property.coords)
    if #(playerCoords - vec3(propertyCoords.x, propertyCoords.y, propertyCoords.z)) > 8.0 then return end
    if property.owner then
        exports.qbx_core:Notify(playerSource, 'Property is already occupied.', 'error')
        return
    end

    -- Determine interval hours from rent type
    local intervalHours = property.rent_interval or 24
    if rentType == 'daily' then intervalHours = 24
    elseif rentType == 'weekly' then intervalHours = 168
    elseif rentType == 'monthly' then intervalHours = 720
    end

    -- Check money
    if player.PlayerData.money.bank < property.price and player.PlayerData.money.cash < property.price then
        exports.qbx_core:Notify(playerSource, 'Not enough money to rent property.', 'error')
        return
    end

    -- Take first payment
    local paid = player.Functions.RemoveMoney('bank', property.price, string.format('Rent deposit for %s', property.property_name))
    if not paid then
        paid = player.Functions.RemoveMoney('cash', property.price, string.format('Rent deposit for %s', property.property_name))
    end
    if not paid then
        exports.qbx_core:Notify(playerSource, 'Payment failed.', 'error')
        return
    end

    -- Set owner
    MySQL.update('UPDATE properties SET owner = ? WHERE id = ?', {player.PlayerData.citizenid, propertyId})
    if invalidateProperty then invalidateProperty(propertyId) end

    -- Create rental record
    local rentalId = createRental(propertyId, player.PlayerData.citizenid, property.price, rentType or 'custom', intervalHours)
    if rentalId then
        recordPayment(rentalId, property.price, 'bank', 'success')
        startRentalThread(rentalId)
    end

    -- Register garages
    if RegisterPropertyGarages then
        RegisterPropertyGarages(propertyId)
    end

    exports.qbx_core:Notify(playerSource, string.format('Successfully rented %s — $%d every %dh', property.property_name, property.price, intervalHours), 'success')

    logger.log({
        source = playerSource,
        event = 'qbx_properties:server:rentPropertyEnhanced',
        message = string.format('Player %s rented property %d (%s) at $%d/%dh', player.PlayerData.citizenid, propertyId, rentType or 'custom', property.price, intervalHours),
        webhook = config.discordWebhook
    })
end)

-- =============================================================================
-- Callbacks
-- =============================================================================

lib.callback.register('qbx_properties:callback:getRentalInfo', function(source)
    local player = exports.qbx_core:GetPlayer(source)
    if not player then return nil end

    local rental = MySQL.single.await(
        'SELECT r.*, p.property_name FROM property_rentals r JOIN properties p ON r.property_id = p.id WHERE r.tenant_citizenid = ? AND r.status IN ("active", "grace") ORDER BY r.id DESC LIMIT 1',
        {player.PlayerData.citizenid}
    )
    return rental
end)

lib.callback.register('qbx_properties:callback:getRentalHistory', function(source)
    local player = exports.qbx_core:GetPlayer(source)
    if not player then return {} end

    return MySQL.query.await(
        'SELECT r.*, p.property_name FROM property_rentals r JOIN properties p ON r.property_id = p.id WHERE r.tenant_citizenid = ? ORDER BY r.created_at DESC LIMIT 20',
        {player.PlayerData.citizenid}
    ) or {}
end)

-- =============================================================================
-- Initialization
-- =============================================================================

Citizen.CreateThreadNow(function()
    Wait(2000) -- Wait for property.lua to finish initialization

    -- Start threads for all active enhanced rentals
    local rentals = getAllActiveRentals()
    for i = 1, #rentals do
        startRentalThread(rentals[i].id)
    end

    if #rentals > 0 then
        print(string.format('[qbx_properties] Started %d enhanced rental billing threads', #rentals))
    end
end)
