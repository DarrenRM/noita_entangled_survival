-- Survival Mode System for Noita Entangled Worlds
-- Main coordinator module that ties together all survival features.
--
-- FEATURES:
-- 1. Kammi house as indestructible base with physical doorways
--    - Host spawns with Kammi item, throws to place base
--    - House interior has "Open Base" zone for storage and upgrades
--    - Location persists across save/reload via Globals
-- 2. Dropped backpack death system
--    - On death: drop wands, spells go into interactable backpack
--    - 5-second respawn delay with countdown
--    - Respawn at base (or default spawn if no base)
-- 3. Base storage (6x6 inventory inside house)
--    - Drop items inside house to deposit
--    - Press E to view/withdraw items
--    - Starter spells generated on first base placement
-- 4. Holy Mountain upgrades
--    - Castle statue spawns in Holy Mountains
--    - Provides upgrade shop similar to base upgrades
--
-- ARCHITECTURE:
-- This module loads sub-modules and coordinates between them:
-- - kammi_house.lua: House placement, detection, spawn point
-- - dropped_backpack.lua: Death backpack creation and UI
-- - base_storage.lua: House interior inventory system
-- - base_upgrades.lua: Purchasable upgrades in the base UI
-- - holy_mountain_upgrades.lua: Holy Mountain upgrade statue

local rpc = net.new_rpc_namespace()

-- Load status effects list for clearing stains on death
dofile_once("data/scripts/status_effects/status_list.lua")
local status_effects = status_effects

-- Use centralized inventory utilities
local inventory_util = dofile_once("mods/quant.ew/files/system/survival/inventory_util.lua")

local module = {}

-- Sub-modules (loaded after this file initializes)
local kammi_house = nil
local dropped_backpack = nil
local base_storage = nil
local base_upgrades = nil
local holy_mountain_upgrades = nil
local upgrade_rewards = nil

-- Survival mode state
local survival_state = {
    house_placed = false,
    house_position = nil,  -- {x, y}
    spawn_point = nil,     -- {x, y} - where players respawn
    dropped_backpacks = {},  -- track active dropped backpacks
}

-- Death/respawn state
local RESPAWN_DELAY = 5.0  -- Seconds to wait before respawning
local death_state = {
    is_dead = false,
    death_time = 0,
    death_location = nil,  -- {x, y}
    last_seconds_left = nil,
}

-- Interaction cooldown
local last_interact_frame = 0
local INTERACT_COOLDOWN_FRAMES = 60  -- 1 second at 60fps

-- Interior offset constants (must match kammi_house.lua)
local INTERIOR_OFFSET_X = 0
local INTERIOR_OFFSET_Y = -20

-- Default player spawn location (from magic_numbers.xml)
local DEFAULT_SPAWN_X = 227
local DEFAULT_SPAWN_Y = -85

-- ============================================================================
-- INITIALIZATION
-- ============================================================================

function module.on_late_init()
    -- Load sub-modules
    kammi_house = dofile_once("mods/quant.ew/files/system/survival/kammi_house.lua")
    dropped_backpack = dofile_once("mods/quant.ew/files/system/survival/dropped_backpack.lua")
    base_storage = dofile_once("mods/quant.ew/files/system/survival/base_storage.lua")
    base_upgrades = dofile_once("mods/quant.ew/files/system/survival/base_upgrades.lua")
    holy_mountain_upgrades = dofile_once("mods/quant.ew/files/system/survival/holy_mountain_upgrades.lua")
    upgrade_rewards = dofile_once("mods/quant.ew/files/system/survival/upgrade_rewards.lua")
    
    -- Pass module references (CrossCall doesn't return values in EW)
    if base_storage and kammi_house then
        base_storage.set_kammi_house(kammi_house)
        kammi_house.set_base_storage(base_storage)
    end
    
    -- Wire up base_upgrades to other modules
    if base_upgrades then
        base_upgrades.set_kammi_house(kammi_house)
    end
    if base_storage and base_upgrades then
        base_storage.set_base_upgrades(base_upgrades)
    end
    
    -- Wire up base_storage and dropped_backpack for side-by-side UI
    if base_storage and dropped_backpack then
        base_storage.set_dropped_backpack(dropped_backpack)
        dropped_backpack.set_base_storage(base_storage)
    end
    
    -- Wire up holy_mountain_upgrades
    if holy_mountain_upgrades then
        holy_mountain_upgrades.set_kammi_house(kammi_house)
        holy_mountain_upgrades.set_base_storage(base_storage)
        holy_mountain_upgrades.set_base_upgrades(base_upgrades)
        -- Load last Holy Mountain checkpoint from persistence
        holy_mountain_upgrades.load_checkpoint_from_globals()
    end
    
    -- Initialize storage (loads from persistence on host)
    if base_storage then
        base_storage.initialize()
    end
    
    -- Initialize dropped backpack system (loads persisted backpacks)
    if dropped_backpack then
        dropped_backpack.initialize()
    end
    
    -- Initialize base upgrades (loads tier from persistence)
    if base_upgrades then
        base_upgrades.initialize()
    end
    
    -- Wire up upgrade_rewards to base_storage
    if upgrade_rewards and base_storage then
        base_storage.set_upgrade_rewards(upgrade_rewards)
    end
    
    -- Initialize upgrade rewards (loads choices from persistence)
    if upgrade_rewards then
        upgrade_rewards.initialize()
    end
    
    print("[Survival] Survival mode initialized")
end

-- ============================================================================
-- PLAYER SPAWN HOOKS
-- ============================================================================

function module.on_local_player_spawn(my_player)
    print("[Survival] Player spawned, is_host: " .. tostring(ctx.is_host))
    
    -- Try to load persisted house location first (for save/reload)
    if kammi_house then
        kammi_house.try_load_persisted_house()
    end
    
    -- Give host the Kammi item on first spawn (only if house not already placed)
    if ctx.is_host and not GameHasFlagRun("survival_kammi_given") then
        -- Check if house was loaded from persistence
        if not (kammi_house and kammi_house.is_placed()) then
            GameAddFlagRun("survival_kammi_given")
            
            -- Give Kammi to host
            if kammi_house then
                kammi_house.give_to_player(my_player.entity)
                GamePrint("Survival Mode: You have the Kammi house item!")
            end
        else
            -- House already exists from persistence, just mark as given
            GameAddFlagRun("survival_kammi_given")
            print("[Survival] House already placed from persistence, not giving new Kammi")
        end
    end
    
    -- Non-host players request sync from host after a short delay
    if not ctx.is_host then
        -- Request storage sync from host
        if base_storage then
            base_storage.request_sync_from_host()
        end
        -- Request dropped backpack sync from host
        if dropped_backpack then
            dropped_backpack.request_sync_from_host()
        end
    end
    
    -- If house is already placed, set up respawn point
    if survival_state.house_placed and survival_state.spawn_point then
        print("[Survival] House already placed, spawn point set")
    end
end

-- ============================================================================
-- DEATH HANDLING - Simple approach like Dead Isn't Dead
-- ============================================================================

function module.handle_player_death(player_entity)
    if not EntityGetIsAlive(player_entity) then
        return false
    end
    
    local x, y = EntityGetTransform(player_entity)
    print("[Survival] Player died at " .. x .. ", " .. y)
    
    -- Use fallback spawn location if no house is placed
    if not survival_state.spawn_point then
        -- Try to use last visited Holy Mountain as fallback
        local holy_mountain_pos = holy_mountain_upgrades and holy_mountain_upgrades.get_last_holy_mountain()
        if holy_mountain_pos then
            survival_state.spawn_point = { x = holy_mountain_pos.x, y = holy_mountain_pos.y }
            GamePrint("No base - respawning at last Holy Mountain")
            print("[Survival] Using Holy Mountain fallback spawn: " .. holy_mountain_pos.x .. ", " .. holy_mountain_pos.y)
        else
            -- Ultimate fallback: game starting location
            survival_state.spawn_point = { x = DEFAULT_SPAWN_X, y = DEFAULT_SPAWN_Y }
            GamePrint("No base placed - respawning at starting location")
            print("[Survival] Using default spawn location: " .. DEFAULT_SPAWN_X .. ", " .. DEFAULT_SPAWN_Y)
        end
    end
    
    -- If already dead (in delay), don't do anything
    if death_state.is_dead then
        print("[Survival] Already in death state, ignoring duplicate death event")
        return true
    end
    
    -- Enter death state FIRST to prevent any duplicate calls
    death_state.is_dead = true
    death_state.death_time = GameGetFrameNum()
    death_state.death_location = { x = x, y = y }
    death_state.last_seconds_left = nil
    
    -- Create dropped backpack with player's spells at death location
    if dropped_backpack then
        dropped_backpack.create_at_death(ctx.my_player, x, y)
    end
    
    -- Drop wands on ground
    drop_wands_at_location(player_entity, x, y)
    
    -- Clear spell inventory (spells are in the backpack now)
    clear_spell_inventory(player_entity)
    
    -- Disable item throwing/usage during death by disabling ItemComponent on all quick inventory items
    -- Items stay in inventory but can't be used/thrown (including Kammis - prevents accidental base relocation)
    disable_quick_inventory_items(player_entity)
    
    -- Spawn ragdoll for visual feedback
    LoadRagdoll("mods/quant.ew/files/system/player/tmp/" .. ctx.my_id .. "_ragdoll.txt", x, y)
    
    -- === SIMPLE DEATH HANDLING (like Dead Isn't Dead) ===
    
    -- 1. Play death sound (game over sound)
    GamePlaySound("data/audio/Desktop/event_cues.bank", "event_cues/game_over/create", x, y)
    
    -- 2. Restore HP to max and make invulnerable
    local damage_model = EntityGetFirstComponentIncludingDisabled(player_entity, "DamageModelComponent")
    if damage_model then
        local max_hp = ComponentGetValue2(damage_model, "max_hp")
        ComponentSetValue2(damage_model, "hp", max_hp)
        ComponentSetValue2(damage_model, "wait_for_kill_flag_on_death", true)
        -- Give lots of invincibility frames
        ComponentSetValue2(damage_model, "mInvincibilityFrames", 60 * 60) -- 60 seconds worth
        -- Disable damage number display during death
        ComponentSetValue2(damage_model, "ui_report_damage", false)
    end
    
    -- 3. Disable controls so player can't move or use wands
    local controls = EntityGetFirstComponentIncludingDisabled(player_entity, "ControlsComponent")
    if controls then
        ComponentSetValue2(controls, "enabled", false)
    end
    
    -- 3b. Clear active item so held items (potions etc) don't stick to player
    local inventory2 = EntityGetFirstComponentIncludingDisabled(player_entity, "Inventory2Component")
    if inventory2 then
        ComponentSetValue2(inventory2, "mActiveItem", 0)
        ComponentSetValue2(inventory2, "mActualActiveItem", 0)
    end
    
    -- 3c. Disable GenomeDataComponent so enemies don't target the player
    local genome_comps = EntityGetComponentIncludingDisabled(player_entity, "GenomeDataComponent") or {}
    for _, comp in ipairs(genome_comps) do
        EntitySetComponentIsEnabled(player_entity, comp, false)
    end
    
    -- 3d. Disable HitboxComponent so player can't be hit
    local hitbox_comps = EntityGetComponentIncludingDisabled(player_entity, "HitboxComponent") or {}
    for _, comp in ipairs(hitbox_comps) do
        EntitySetComponentIsEnabled(player_entity, comp, false)
    end
    
    -- 3e. Add polymorph immunity during death
    -- This prevents the player from being polymorphed by broken potions or enemy attacks
    local polymorph_immunity = EntityAddComponent2(player_entity, "VariableStorageComponent", {
        name = "survival_polymorph_immunity",
        value_bool = true,
    })
    -- Also add the actual effect that prevents polymorph
    -- The game checks for YOURPOLYMORPHIMMUNE effect to prevent polymorph
    local effect_entity = LoadGameEffectEntityTo(player_entity, "data/entities/misc/effect_protection_polymorph.xml")
    if effect_entity and effect_entity ~= 0 then
        -- Store the effect entity so we can remove it on respawn
        death_state.polymorph_immunity_effect = effect_entity
        print("[Survival] Added polymorph immunity effect")
    end
    
    -- 3f. Clear all stain effects (blood, slime, etc.) - including on children (cape)
    local function clear_all_stains(entity)
        if not entity or not EntityGetIsAlive(entity) then return end
        
        -- Clear stains on this entity
        if status_effects then
            local effect_data = EntityGetFirstComponentIncludingDisabled(entity, "StatusEffectDataComponent")
            if effect_data then
                for _, effect in pairs(status_effects) do
                    EntityRemoveStainStatusEffect(entity, effect.id)
                    EntityRemoveIngestionStatusEffect(entity, effect.id)
                end
            end
        end
        
        -- Also clear the visual stain data directly
        local stain_comp = EntityGetFirstComponentIncludingDisabled(entity, "SpriteStainsComponent")
        if stain_comp then
            -- Reset stain state by disabling and re-enabling the component
            EntitySetComponentIsEnabled(entity, stain_comp, false)
            EntitySetComponentIsEnabled(entity, stain_comp, true)
        end
        
        -- Recursively clear on children (cape, etc.)
        local children = EntityGetAllChildren(entity) or {}
        for _, child in ipairs(children) do
            clear_all_stains(child)
        end
    end
    
    clear_all_stains(player_entity)
    print("[Survival] Cleared stain effects on player and children")
    
    -- 4. Kill the cape during death - we'll recreate it on respawn
    -- The cape is a child entity named "cape" with VerletPhysicsComponent
    local children = EntityGetAllChildren(player_entity) or {}
    for _, child in ipairs(children) do
        if EntityGetName(child) == "cape" then
            EntityKill(child)
            print("[Survival] Killed cape entity")
            break
        end
    end
    
    -- 5. COMPLETELY hide player during death countdown (alpha = 0)
    local function hide_player_visuals(entity)
        if not entity or not EntityGetIsAlive(entity) then return end
        
        -- Set alpha to 0 (completely invisible) on this entity's sprites
        local sprites = EntityGetComponentIncludingDisabled(entity, "SpriteComponent") or {}
        for _, sprite in ipairs(sprites) do
            ComponentSetValue2(sprite, "alpha", 0.0)
        end
        
        -- Recursively process all children
        local children = EntityGetAllChildren(entity) or {}
        for _, child in ipairs(children) do
            hide_player_visuals(child)
        end
    end
    
    hide_player_visuals(player_entity)
    print("[Survival] Hid player visuals completely (alpha=0)")
    
    -- 5. Keep player at death location during countdown
    EntitySetTransform(player_entity, x, y)
    
    print("[Survival] Entered death state - waiting " .. RESPAWN_DELAY .. " seconds")
    GamePrint("You died! Respawning in " .. RESPAWN_DELAY .. " seconds...")
    
    return true  -- We handled the death
end

function module.respawn_player()
    local player_entity = ctx.my_player.entity
    if not player_entity or not EntityGetIsAlive(player_entity) then
        return
    end
    
    print("[Survival] Respawning player...")
    
    -- Helper function to restore visuals (sprites)
    local function restore_player_visuals(entity)
        if not entity or not EntityGetIsAlive(entity) then return end
        
        -- Restore alpha on sprites
        local sprites = EntityGetComponentIncludingDisabled(entity, "SpriteComponent") or {}
        for _, sprite in ipairs(sprites) do
            ComponentSetValue2(sprite, "alpha", 1.0)
        end
        
        -- Recursively process all children
        local children = EntityGetAllChildren(entity) or {}
        for _, child in ipairs(children) do
            restore_player_visuals(child)
        end
    end
    
    -- Recreate the cape (we killed it during death)
    -- Use the same cape file that player_sync.lua uses
    local x, y = EntityGetTransform(player_entity)
    local cape_file = "mods/quant.ew/files/system/player/tmp/" .. ctx.my_id .. "_cape.xml"
    local new_cape = EntityLoad(cape_file, x, y)
    if new_cape and new_cape ~= 0 then
        EntityAddChild(player_entity, new_cape)
        print("[Survival] Recreated cape entity")
    end
    
    -- 1. Re-enable controls
    local controls = EntityGetFirstComponentIncludingDisabled(player_entity, "ControlsComponent")
    if controls then
        ComponentSetValue2(controls, "enabled", true)
    end
    
    -- 1b. Re-enable GenomeDataComponent so enemies can target player again
    local genome_comps = EntityGetComponentIncludingDisabled(player_entity, "GenomeDataComponent") or {}
    for _, comp in ipairs(genome_comps) do
        EntitySetComponentIsEnabled(player_entity, comp, true)
    end
    
    -- 1c. Re-enable HitboxComponent so player can be hit again
    local hitbox_comps = EntityGetComponentIncludingDisabled(player_entity, "HitboxComponent") or {}
    for _, comp in ipairs(hitbox_comps) do
        EntitySetComponentIsEnabled(player_entity, comp, true)
    end
    
    -- 1d. Remove polymorph immunity effect
    if death_state.polymorph_immunity_effect and EntityGetIsAlive(death_state.polymorph_immunity_effect) then
        EntityKill(death_state.polymorph_immunity_effect)
        print("[Survival] Removed polymorph immunity effect")
    end
    death_state.polymorph_immunity_effect = nil
    
    -- Also remove the VariableStorageComponent we added
    local var_comps = EntityGetComponentIncludingDisabled(player_entity, "VariableStorageComponent") or {}
    for _, comp in ipairs(var_comps) do
        if ComponentGetValue2(comp, "name") == "survival_polymorph_immunity" then
            EntityRemoveComponent(player_entity, comp)
            break
        end
    end
    
    -- 1e. Re-enable quick inventory items (potions, Kammi, etc.)
    enable_quick_inventory_items(player_entity)
    
    -- 2. Teleport to spawn point
    EntitySetTransform(player_entity, survival_state.spawn_point.x, survival_state.spawn_point.y)
    
    -- 3. Reset velocity
    local char_comp = EntityGetFirstComponentIncludingDisabled(player_entity, "CharacterDataComponent")
    if char_comp then
        ComponentSetValue2(char_comp, "mVelocity", 0, 0)
    end
    
    -- 4. Set health to full and give brief spawn protection
    local damage_model = EntityGetFirstComponentIncludingDisabled(player_entity, "DamageModelComponent")
    if damage_model then
        local max_hp = ComponentGetValue2(damage_model, "max_hp")
        ComponentSetValue2(damage_model, "hp", max_hp)
        ComponentSetValue2(damage_model, "mInvincibilityFrames", 120) -- 2 seconds
        -- Clear any fire/stains
        ComponentSetValue2(damage_model, "mFireProbability", 0)
        ComponentSetValue2(damage_model, "mFireFramesLeft", 0)
        ComponentSetValue2(damage_model, "air_in_lungs", ComponentGetValue2(damage_model, "air_in_lungs_max"))
        -- Re-enable damage number display
        ComponentSetValue2(damage_model, "ui_report_damage", true)
    end
    
    -- 4b. Clear ALL stains again on respawn (in case any accumulated during death countdown)
    local function clear_all_stains_respawn(entity)
        if not entity or not EntityGetIsAlive(entity) then return end
        
        -- Clear stains on this entity
        if status_effects then
            local effect_data = EntityGetFirstComponentIncludingDisabled(entity, "StatusEffectDataComponent")
            if effect_data then
                for _, effect in pairs(status_effects) do
                    EntityRemoveStainStatusEffect(entity, effect.id)
                    EntityRemoveIngestionStatusEffect(entity, effect.id)
                end
            end
        end
        
        -- Also clear the visual stain data directly
        local stain_comp = EntityGetFirstComponentIncludingDisabled(entity, "SpriteStainsComponent")
        if stain_comp then
            -- Reset stain state by disabling and re-enabling the component
            EntitySetComponentIsEnabled(entity, stain_comp, false)
            EntitySetComponentIsEnabled(entity, stain_comp, true)
        end
        
        -- Recursively clear on children (cape, etc.)
        local children = EntityGetAllChildren(entity) or {}
        for _, child in ipairs(children) do
            clear_all_stains_respawn(child)
        end
    end
    clear_all_stains_respawn(player_entity)
    print("[Survival] Cleared stains on respawn")
    
    -- 5. Give starter wands
    give_starter_loadout(player_entity)
    
    -- 6. Restore player colors/cosmetics (EW custom sprites)
    -- This restores the player's chosen color from the launcher
    local cos = dofile_once("mods/quant.ew/files/system/player/player_cosmetics.lua")
    if cos then
        cos.player_color(player_entity)
        cos.player_cosmetics(player_entity)
        print("[Survival] Restored player cosmetics")
    end
    
    -- 7. Restore player visuals AFTER cosmetics (so alpha is correct)
    restore_player_visuals(player_entity)
    print("[Survival] Restored player visuals (sprites + cape)")
    
    -- 7b. Fix inventory item sprites - disable "enabled_in_hand" on all inventory items
    -- This prevents items from appearing stuck to the player
    local children = EntityGetAllChildren(player_entity) or {}
    for _, child in ipairs(children) do
        if EntityGetName(child) == "inventory_quick" then
            local items = EntityGetAllChildren(child) or {}
            for _, item in ipairs(items) do
                -- Disable in_hand sprites, enable inventory sprites
                EntitySetComponentsWithTagEnabled(item, "enabled_in_hand", false)
                EntitySetComponentsWithTagEnabled(item, "enabled_in_world", false)
                EntitySetComponentsWithTagEnabled(item, "enabled_in_inventory", true)
            end
            break
        end
    end
    print("[Survival] Fixed inventory item sprites")
    
    -- 8. Mark player as inside the house
    if kammi_house then
        kammi_house.set_player_inside(true)
    end
    
    -- 9. Notify other players
    rpc.player_respawned(ctx.my_id, survival_state.spawn_point.x, survival_state.spawn_point.y)
    
    GamePrint("You respawned at base! Your items are at death location.")
    print("[Survival] Respawn complete")
    
    death_state.is_dead = false
end

-- ============================================================================
-- HELPER FUNCTIONS
-- ============================================================================

function drop_wands_at_location(player_entity, x, y)
    local children = EntityGetAllChildren(player_entity) or {}
    
    for _, child in ipairs(children) do
        if EntityGetName(child) == "inventory_quick" then
            local items = EntityGetAllChildren(child) or {}
            local offset = 0
            
            for _, item in ipairs(items) do
                -- Check if it's a wand (has AbilityComponent with use_gun_script)
                local ability = EntityGetFirstComponentIncludingDisabled(item, "AbilityComponent")
                if ability and ComponentGetValue2(ability, "use_gun_script") then
                    -- Remove from inventory
                    EntityRemoveFromParent(item)
                    
                    -- Position near death location
                    local drop_x = x + (offset - 1) * 20
                    EntitySetTransform(item, drop_x, y - 10)
                    
                    -- Enable in world (standard item tags)
                    -- This should handle sprites properly via the tag system
                    EntitySetComponentsWithTagEnabled(item, "enabled_in_world", true)
                    EntitySetComponentsWithTagEnabled(item, "enabled_in_hand", false)
                    EntitySetComponentsWithTagEnabled(item, "enabled_in_inventory", false)
                    
                    -- Explicitly enable physics so wand falls
                    local physics = EntityGetFirstComponentIncludingDisabled(item, "PhysicsBodyComponent")
                    if physics then
                        EntitySetComponentIsEnabled(item, physics, true)
                    end
                    
                    -- Only enable sprites tagged for world display (not spell children)
                    -- The "enabled_in_world" tag should have handled this, but just in case
                    -- we only touch the wand's own sprites, NOT children (which are spells)
                    local sprites = EntityGetComponentIncludingDisabled(item, "SpriteComponent") or {}
                    for _, sprite in ipairs(sprites) do
                        -- Only enable if it has the enabled_in_world tag or no special tags
                        if ComponentHasTag(sprite, "enabled_in_world") then
                            EntitySetComponentIsEnabled(item, sprite, true)
                        end
                    end
                    
                    offset = offset + 1
                    print("[Survival] Dropped wand at " .. drop_x .. ", " .. (y - 10))
                end
            end
            break
        end
    end
end

function clear_spell_inventory(player_entity)
    local children = EntityGetAllChildren(player_entity) or {}
    local cleared_count = 0
    
    for _, child in ipairs(children) do
        if EntityGetName(child) == "inventory_full" then
            local items = EntityGetAllChildren(child) or {}
            for _, item in ipairs(items) do
                EntityKill(item)
                cleared_count = cleared_count + 1
            end
            break
        end
    end
    
    print("[Survival] Cleared " .. cleared_count .. " spells from inventory")
end

-- Disable items in quick inventory during death (prevents throwing/using)
-- Items stay in inventory but can't be interacted with
function disable_quick_inventory_items(player_entity)
    local children = EntityGetAllChildren(player_entity) or {}
    local disabled_count = 0
    
    for _, child in ipairs(children) do
        if EntityGetName(child) == "inventory_quick" then
            local items = EntityGetAllChildren(child) or {}
            
            for _, item in ipairs(items) do
                -- Disable ItemComponent so item can't be thrown/used
                local item_comp = EntityGetFirstComponentIncludingDisabled(item, "ItemComponent")
                if item_comp then
                    EntitySetComponentIsEnabled(item, item_comp, false)
                    disabled_count = disabled_count + 1
                end
                
                -- Also disable AbilityComponent to prevent any usage
                local ability_comp = EntityGetFirstComponentIncludingDisabled(item, "AbilityComponent")
                if ability_comp then
                    EntitySetComponentIsEnabled(item, ability_comp, false)
                end
            end
            break
        end
    end
    
    print("[Survival] Disabled " .. disabled_count .. " items in quick inventory")
end

-- Re-enable items in quick inventory on respawn
function enable_quick_inventory_items(player_entity)
    local children = EntityGetAllChildren(player_entity) or {}
    local enabled_count = 0
    
    for _, child in ipairs(children) do
        if EntityGetName(child) == "inventory_quick" then
            local items = EntityGetAllChildren(child) or {}
            
            for _, item in ipairs(items) do
                -- Re-enable ItemComponent
                local item_comp = EntityGetFirstComponentIncludingDisabled(item, "ItemComponent")
                if item_comp then
                    EntitySetComponentIsEnabled(item, item_comp, true)
                    enabled_count = enabled_count + 1
                end
                
                -- Re-enable AbilityComponent
                local ability_comp = EntityGetFirstComponentIncludingDisabled(item, "AbilityComponent")
                if ability_comp then
                    EntitySetComponentIsEnabled(item, ability_comp, true)
                end
            end
            break
        end
    end
    
    print("[Survival] Re-enabled " .. enabled_count .. " items in quick inventory")
end

function give_starter_loadout(player_entity)
    local x, y = EntityGetTransform(player_entity)
    
    -- Use the same wands as vanilla game start
    local wands = {
        "data/entities/items/starting_wand_rng.xml",
        "data/entities/items/starting_bomb_wand_rng.xml"
    }
    
    local first_wand = nil
    
    -- Find inventory_quick
    local children = EntityGetAllChildren(player_entity) or {}
    local inventory_quick = nil
    for _, child in ipairs(children) do
        if EntityGetName(child) == "inventory_quick" then
            inventory_quick = child
            break
        end
    end
    
    if inventory_quick then
        -- Move any existing items in slots 0 and 1 to higher slots
        local items = EntityGetAllChildren(inventory_quick) or {}
        local used_slots = {}
        
        -- First pass: find all used slots
        for _, item in ipairs(items) do
            local item_comp = EntityGetFirstComponentIncludingDisabled(item, "ItemComponent")
            if item_comp then
                local sx, sy = ComponentGetValue2(item_comp, "inventory_slot")
                used_slots[sx] = item
            end
        end
        
        -- Move items from slots 0 and 1 to higher slots (starting at slot 4)
        local next_free = 4
        for slot = 0, 1 do
            if used_slots[slot] then
                -- Find a free slot starting from 4
                while used_slots[next_free] do
                    next_free = next_free + 1
                end
                
                local item = used_slots[slot]
                local item_comp = EntityGetFirstComponentIncludingDisabled(item, "ItemComponent")
                if item_comp then
                    ComponentSetValue2(item_comp, "inventory_slot", next_free, 0)
                    used_slots[next_free] = item
                    used_slots[slot] = nil
                    print("[Survival] Moved item from slot " .. slot .. " to slot " .. next_free)
                end
                next_free = next_free + 1
            end
        end
        
        -- Add wands to slots 0 and 1
        for i, wand_path in ipairs(wands) do
            local wand = EntityLoad(wand_path, x, y)
            if wand and wand ~= 0 then
                EntityAddChild(inventory_quick, wand)
                
                local slot = i - 1  -- Slot 0 for first wand, slot 1 for second
                
                local item_comp = EntityGetFirstComponentIncludingDisabled(wand, "ItemComponent")
                if item_comp then
                    ComponentSetValue2(item_comp, "inventory_slot", slot, 0)
                    ComponentSetValue2(item_comp, "has_been_picked_by_player", true)
                end
                
                -- Set correct visibility tags for inventory
                -- Note: enabled_in_hand will be managed by the game when item becomes active
                EntitySetComponentsWithTagEnabled(wand, "enabled_in_world", false)
                EntitySetComponentsWithTagEnabled(wand, "enabled_in_inventory", true)
                
                if i == 1 then first_wand = wand end
                print("[Survival] Gave wand in slot " .. slot .. ": " .. wand_path)
            end
        end
    end
    
    -- Set active item to first wand
    if first_wand then
        local inventory2 = EntityGetFirstComponentIncludingDisabled(player_entity, "Inventory2Component")
        if inventory2 then
            ComponentSetValue2(inventory2, "mActiveItem", first_wand)
            ComponentSetValue2(inventory2, "mActualActiveItem", first_wand)
            
            -- Enable "enabled_in_hand" components for the active wand so it can fire
            EntitySetComponentsWithTagEnabled(first_wand, "enabled_in_hand", true)
            print("[Survival] Set first wand as active and enabled in_hand components")
        end
    end
end

-- ============================================================================
-- HOUSE MANAGEMENT
-- ============================================================================

function module.set_house_placed(x, y)
    survival_state.house_placed = true
    survival_state.house_position = { x = x, y = y }
    -- Use the same spawn point as kammi_house's interior_pos (for "Enter Base")
    -- This ensures respawn location matches the teleport location
    if kammi_house then
        survival_state.spawn_point = kammi_house.get_spawn_point()
    end
    if not survival_state.spawn_point then
        -- Fallback if kammi_house isn't ready yet - use same offsets as kammi_house.lua
        survival_state.spawn_point = { x = x + INTERIOR_OFFSET_X, y = y + INTERIOR_OFFSET_Y }
    end
    
    GameAddFlagRun("survival_house_placed")
    
    -- Generate starter spells in base storage (only on first placement)
    if base_storage then
        base_storage.on_house_placed()
    end
    
    -- Sync to other players
    rpc.house_placed(x, y)
    
    print("[Survival] House placed at " .. x .. ", " .. y)
    print("[Survival] Spawn point set to " .. survival_state.spawn_point.x .. ", " .. survival_state.spawn_point.y)
    GamePrint("Base established! You will respawn here on death.")
end

function module.get_spawn_point()
    return survival_state.spawn_point
end

function module.is_house_placed()
    return survival_state.house_placed
end

-- ============================================================================
-- WORLD UPDATE
-- ============================================================================

function module.on_world_update()
    -- Handle death delay and respawn
    if death_state.is_dead then
        local current_frame = GameGetFrameNum()
        local frames_passed = current_frame - death_state.death_time
        local frames_delay = RESPAWN_DELAY * 60
        
        -- Display countdown
        if frames_passed < frames_delay then
            local seconds_left = math.ceil((frames_delay - frames_passed) / 60)
            
            -- Only print when second changes
            if seconds_left ~= death_state.last_seconds_left then
                GamePrint("Respawning in " .. seconds_left .. "...")
                death_state.last_seconds_left = seconds_left
            end
            
            -- Keep player at death location during countdown
            if death_state.death_location and ctx.my_player.entity then
                EntitySetTransform(ctx.my_player.entity, death_state.death_location.x, death_state.death_location.y)
                
                -- Kill cape if player_sync.lua recreated it
                local children = EntityGetAllChildren(ctx.my_player.entity) or {}
                for _, child in ipairs(children) do
                    if EntityGetName(child) == "cape" then
                        EntityKill(child)
                        break
                    end
                end
            end
            
            return -- Skip other updates while dead
        else
            -- Time to respawn
            module.respawn_player()
            return
        end
    end

    -- Update kammi house (handles placement detection, proximity check, and prompt rendering)
    local house_handled_interaction = false
    if kammi_house then
        -- Check for house placement
        kammi_house.check_for_placed_house()
        
        -- Check proximity and update prompt
        kammi_house.check_proximity_and_prompt()
        
        -- Check for E key interaction (returns true if handled)
        house_handled_interaction = kammi_house.check_interaction()
        
        -- Render prompt if near house
        kammi_house.render_prompt()
        
        -- Sync spawn point from kammi_house
        local house_spawn = kammi_house.get_spawn_point()
        if house_spawn and not survival_state.house_placed then
            survival_state.house_placed = true
            survival_state.spawn_point = house_spawn
            GameAddFlagRun("survival_house_placed")
        end
    end
    
    -- Check for interaction key (E) near chests/dropped backpacks
    -- Only if house didn't already handle the E press
    if not house_handled_interaction then
        -- Check cooldown
        local current_frame = GameGetFrameNum()
        if current_frame - last_interact_frame >= INTERACT_COOLDOWN_FRAMES then
            local e_pressed = InputIsKeyJustDown(18)  -- E key
            
            -- Also check control binding
            if not e_pressed and ctx.my_player and ctx.my_player.entity then
                local controls = EntityGetFirstComponentIncludingDisabled(ctx.my_player.entity, "ControlsComponent")
                if controls then
                    e_pressed = ComponentGetValue2(controls, "mButtonDownInteract")
                end
            end
            
            if e_pressed then
                -- Don't process E key if there's a vanilla pickable item nearby
                -- This prevents our interaction from stealing the E press from vanilla pickups
                local should_process = true
                if ctx.my_player and ctx.my_player.entity then
                    local px, py = EntityGetTransform(ctx.my_player.entity)
                    if px and py and inventory_util.is_vanilla_pickup_nearby(px, py) then
                        should_process = false
                    end
                end
                
                if should_process and check_nearby_interactables() then
                    last_interact_frame = current_frame
                end
            end
        end
    end
    
    -- Check proximity and render prompts for dropped backpacks
    if dropped_backpack then
        dropped_backpack.check_proximity()
        dropped_backpack.render_prompt()
        dropped_backpack.render_ui()
        dropped_backpack.cleanup_empty_backpacks()  -- Safety net for sync issues
    end
    
    -- Base storage: check for deposits and render UI
    if base_storage then
        -- Only check for deposits if house is placed and player is inside
        if survival_state.house_placed and kammi_house and kammi_house.is_player_inside() then
            base_storage.check_for_deposits()
        end
        
        -- Render UI if open
        base_storage.render_ui()
    end
    
    -- Holy Mountain upgrades: update and render
    if holy_mountain_upgrades then
        holy_mountain_upgrades.on_world_update()
        holy_mountain_upgrades.render()
    end
    
    -- Upgrade rewards: render selection UI (if open)
    if upgrade_rewards then
        upgrade_rewards.render()
    end
end

-- Returns true if an interaction was triggered
function check_nearby_interactables()
    if ctx.my_player == nil or ctx.my_player.entity == nil then
        return false
    end
    
    local x, y = EntityGetTransform(ctx.my_player.entity)
    local interact_radius = 40
    
    -- Check for dropped backpacks
    local backpacks = EntityGetInRadiusWithTag(x, y, interact_radius, "survival_dropped_backpack")
    if backpacks and #backpacks > 0 then
        print("[Survival] Found dropped backpack nearby, opening...")
        if dropped_backpack then
            dropped_backpack.open(backpacks[1])
            return true
        end
    end
    
    return false
end

-- ============================================================================
-- RPC FUNCTIONS (Network sync)
-- ============================================================================

rpc.opts_reliable()
rpc.opts_everywhere()
function rpc.house_placed(x, y)
    survival_state.house_placed = true
    survival_state.house_position = { x = x, y = y }
    -- Use the same interior offset as kammi_house.lua for consistent spawn location
    survival_state.spawn_point = { x = x + INTERIOR_OFFSET_X, y = y + INTERIOR_OFFSET_Y }
    
    GameAddFlagRun("survival_house_placed")
    
    if ctx.rpc_peer_id ~= ctx.my_id then
        GamePrint("Base established by " .. (ctx.rpc_player_data.name or "host"))
    end
    
    print("[Survival] RPC: House placed, spawn point: " .. survival_state.spawn_point.x .. ", " .. survival_state.spawn_point.y)
end

rpc.opts_reliable()
rpc.opts_everywhere()
function rpc.player_respawned(peer_id, x, y)
    if peer_id ~= ctx.my_id then
        local player_data = ctx.players[peer_id]
        if player_data then
            GamePrint((player_data.name or "Player") .. " respawned at base")
        end
    end
end

-- ============================================================================
-- CROSS-CALL REGISTRATION
-- ============================================================================

-- Allow other systems to check if survival mode should handle death
util.add_cross_call("survival_handle_death", function(player_entity)
    return module.handle_player_death(player_entity)
end)

-- Allow kammi_house to register house placement
util.add_cross_call("survival_house_placed", function(x, y)
    module.set_house_placed(x, y)
end)

-- Allow kammi_house to notify about base relocation
util.add_cross_call("survival_base_relocated", function(new_x, new_y, old_x, old_y)
    print("[Survival] Base relocated from " .. old_x .. "," .. old_y .. " to " .. new_x .. "," .. new_y)

    -- Update spawn point to new location
    survival_state.spawn_point = {
        x = new_x + INTERIOR_OFFSET_X,
        y = new_y + INTERIOR_OFFSET_Y
    }

    print("[Survival] New spawn point: " .. survival_state.spawn_point.x .. ", " .. survival_state.spawn_point.y)

    -- Update base portal position if it exists
    if holy_mountain_upgrades and holy_mountain_upgrades.on_base_relocated then
        holy_mountain_upgrades.on_base_relocated()
    end
end)

-- Check if survival mode is active
util.add_cross_call("survival_is_active", function()
    return ctx.proxy_opt.survival_mode == true
end)

-- Open dropped backpack (called via proximity detection, kept for potential future use)
util.add_cross_call("survival_open_dropped_backpack", function(entity_id)
    if dropped_backpack then
        dropped_backpack.open(entity_id)
    end
end)

-- Place house (from kammi throw script)
util.add_cross_call("survival_place_house", function(x, y)
    if kammi_house then
        kammi_house.place_house(x, y)
    end
end)

return module
