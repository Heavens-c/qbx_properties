return {
    apartmentStash = {
        slots = 50,
        maxWeight = 150000
    },
    discordWebhook = nil, -- Replace nil with your webhook if you chose to use discord logging over ox_lib logging

    -- Sell refund percentage (0-100)
    sellRefundPercent = 50,

    -- Rental system defaults
    rentalDefaults = {
        gracePeriodHours = 24,   -- Hours before eviction after failed payment
        notifyBeforeHours = 12,  -- Notify tenant X hours before payment (future use)
    },

    -- Garage resource auto-detection order
    -- Set to 'qbx_garages' or 'jg-advancedgarages' to force a specific resource
    -- Set to 'auto' to detect automatically (checks qbx_garages first, then jg-advancedgarages)
    garageProvider = 'auto',

    -- Property limits per player (nil = unlimited)
    maxPropertiesPerPlayer = nil,

    -- Realtor commission percentage (0-100, nil to disable)
    realtorCommission = nil,
}