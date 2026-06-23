-- =============================================================================
-- qbx_properties v2 Migration
-- This migration is ADDITIVE ONLY. No existing columns are removed or renamed.
-- Safe to run multiple times (IF NOT EXISTS / IF NOT EXISTS guards).
-- =============================================================================

-- 1. Add interior_type column to distinguish shell/IPL/MLO
ALTER TABLE `properties`
    ADD COLUMN IF NOT EXISTS `interior_type` ENUM('shell', 'ipl', 'mlo') NOT NULL DEFAULT 'shell' AFTER `interior`;

-- 2. Add building_id for multi-unit support (NULL = standalone property)
ALTER TABLE `properties`
    ADD COLUMN IF NOT EXISTS `building_id` INT DEFAULT NULL AFTER `id`;

-- 3. Add unit_number for apartments within buildings
ALTER TABLE `properties`
    ADD COLUMN IF NOT EXISTS `unit_number` VARCHAR(20) DEFAULT NULL AFTER `building_id`;

-- 4. Add routing_bucket for instanced interiors
ALTER TABLE `properties`
    ADD COLUMN IF NOT EXISTS `routing_bucket` INT DEFAULT NULL AFTER `interior_type`;

-- 5. Add mlo_coords for MLO interior coordinates (separate from entrance coords)
ALTER TABLE `properties`
    ADD COLUMN IF NOT EXISTS `mlo_coords` JSON DEFAULT NULL AFTER `routing_bucket`;

-- 6. Backfill interior_type for existing properties
-- Shells have numeric interior values (hash numbers)
UPDATE `properties` SET `interior_type` = 'shell' WHERE `interior` REGEXP '^-?[0-9]+$' AND `interior_type` = 'shell';
-- IPLs have string names
UPDATE `properties` SET `interior_type` = 'ipl' WHERE `interior` NOT REGEXP '^-?[0-9]+$' AND `interior_type` = 'shell';

-- 7. Buildings table
CREATE TABLE IF NOT EXISTS `property_buildings` (
    `id` INT NOT NULL AUTO_INCREMENT,
    `name` VARCHAR(255) NOT NULL,
    `coords` JSON NOT NULL,
    `max_units` INT DEFAULT NULL,
    `created_by` VARCHAR(50) DEFAULT NULL,
    `created_at` TIMESTAMP DEFAULT CURRENT_TIMESTAMP,
    PRIMARY KEY (`id`)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

-- 8. Property garages table (replaces inline JSON column over time)
CREATE TABLE IF NOT EXISTS `property_garages` (
    `id` INT NOT NULL AUTO_INCREMENT,
    `property_id` INT NOT NULL,
    `label` VARCHAR(255) NOT NULL DEFAULT 'Garage',
    `coords` JSON NOT NULL,
    `heading` FLOAT NOT NULL DEFAULT 0.0,
    `vehicle_type` VARCHAR(50) NOT NULL DEFAULT 'car',
    `spawn_points` JSON DEFAULT NULL,
    PRIMARY KEY (`id`),
    FOREIGN KEY (`property_id`) REFERENCES `properties` (`id`) ON DELETE CASCADE
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

-- 9. Dynamic interactions table (supplements interact_options JSON)
CREATE TABLE IF NOT EXISTS `property_interactions` (
    `id` INT NOT NULL AUTO_INCREMENT,
    `property_id` INT NOT NULL,
    `type` VARCHAR(50) NOT NULL,
    `label` VARCHAR(255) DEFAULT NULL,
    `coords` JSON NOT NULL,
    `metadata` JSON DEFAULT NULL,
    PRIMARY KEY (`id`),
    FOREIGN KEY (`property_id`) REFERENCES `properties` (`id`) ON DELETE CASCADE
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

-- 10. Rental tracking table
CREATE TABLE IF NOT EXISTS `property_rentals` (
    `id` INT NOT NULL AUTO_INCREMENT,
    `property_id` INT NOT NULL,
    `tenant_citizenid` VARCHAR(50) NOT NULL,
    `rent_amount` INT NOT NULL,
    `rent_type` ENUM('daily', 'weekly', 'monthly', 'custom') NOT NULL DEFAULT 'custom',
    `rent_interval_hours` INT NOT NULL DEFAULT 24,
    `grace_period_hours` INT NOT NULL DEFAULT 24,
    `last_payment` TIMESTAMP DEFAULT CURRENT_TIMESTAMP,
    `next_payment` TIMESTAMP DEFAULT NULL,
    `missed_payments` INT NOT NULL DEFAULT 0,
    `status` ENUM('active', 'grace', 'expired', 'evicted', 'cancelled') NOT NULL DEFAULT 'active',
    `created_at` TIMESTAMP DEFAULT CURRENT_TIMESTAMP,
    PRIMARY KEY (`id`),
    FOREIGN KEY (`property_id`) REFERENCES `properties` (`id`) ON DELETE CASCADE
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

-- 11. Rental payment history
CREATE TABLE IF NOT EXISTS `property_rental_payments` (
    `id` INT NOT NULL AUTO_INCREMENT,
    `rental_id` INT NOT NULL,
    `amount` INT NOT NULL,
    `payment_method` VARCHAR(20) NOT NULL DEFAULT 'bank',
    `status` ENUM('success', 'failed') NOT NULL,
    `paid_at` TIMESTAMP DEFAULT CURRENT_TIMESTAMP,
    PRIMARY KEY (`id`),
    FOREIGN KEY (`rental_id`) REFERENCES `property_rentals` (`id`) ON DELETE CASCADE
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;
