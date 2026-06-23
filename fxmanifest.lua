fx_version 'cerulean'
game 'gta5'

name 'qbx_properties'
description 'Feature rich property system with MLO support, multi-unit buildings, rentals, garages, and decorations'
repository 'https://github.com/Qbox-project/qbx_properties'
version '0.2.0'

ox_lib 'locale'

shared_scripts {
    '@ox_lib/init.lua',
    '@qbx_core/modules/lib.lua',
    'shared/main.lua',
}

client_scripts {
    '@qbx_core/modules/playerdata.lua',
    'client/apartmentselect.lua',
    'client/property.lua',
    'client/realtor.lua',
    'client/dataview.lua',
    'client/decorating.lua',
    'client/interactions.lua',
    'client/garages.lua',
}

server_scripts {
    '@oxmysql/lib/MySQL.lua',
    'server/property.lua',
    'server/apartmentselect.lua',
    'server/realtor.lua',
    'server/buildings.lua',
    'server/rentals.lua',
    'server/interactions.lua',
    --'server/decorating.js' only used for taking screenshots of furniture
}

files {
    'config/client.lua',
    'config/shared.lua',
    'locales/*.json',
    'screenshots/*.webp',
    'migration_v2.sql',
}

lua54 'yes'
use_experimental_fxv2_oal 'true'