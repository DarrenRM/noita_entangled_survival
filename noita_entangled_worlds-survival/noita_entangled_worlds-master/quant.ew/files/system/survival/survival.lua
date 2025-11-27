-- Survival Mode System for Noita Entangled Worlds
-- Main coordinator module that ties together all survival features.
--
-- FEATURES:
-- 1. Kammi house as indestructible base with physical doorways
--    - Host spawns with Kammi item, throws to place base
--    - House interior has "Open Base" zone for storage and upgrades
--    - Location persists across save/reload via Globals
--
-- 2. Player Revival System (replaces instant respawn)
--    - When a player dies, they enter "downed" state (invisible, invulnerable)
--    - Items are NOT dropped immediately - held until respawn decision
--    - System broadcasts "[PlayerName] is down!" to all players
--    
--    SELF-RESPAWN (Hold E for 5 seconds):
--    - Downed player can hold E to respawn at base
--    - Progress bar fills over 5 seconds
--    - When complete: drops wands/backpack at death location, teleports to base
--    - Full health on respawn
--    
--    PLAYER REVIVAL (Hold E near downed player):
--    - Alive players within 30px of downed player see "Press E to Revive"
--    - Hold E for 5 seconds to revive teammate
--    - Revived player KEEPS all items (wands, spells, potions)
--    - Revived with HALF health (balance penalty)
--    - Revives in place at death location
--    - If reviver releases E or moves away, revival is cancelled
--
-- 3. Base storage (6x6 inventory inside house)
--    - Drop items inside house to deposit
--    - Press E to view/withdraw items
--    - Starter spells generated on first base placement
--
-- 4. Holy Mountain upgrades
--    - Castle statue spawns in Holy Mountains (HM1-6 auto-detected, HM7 fixed position)
--    - Provides upgrade shop similar to base upgrades
--    - Upgrades unlock based on ACTUAL Holy Mountain tier (not visit order)
--    - HM7 unlocks Base Portal for ALL players (teleports to chunk 7,14)
--
-- 5. Base Portal (unlocked at Holy Mountain 7)
--    - Portal spawns 100px above base when any player reaches HM7
--    - Teleports players to coordinates 3840, 7395 (chunk 7,14)
--    - Portal relocates when base is moved
--    - Shared unlock - when one player reaches HM7, all players get the portal
--
-- ARCHITECTURE:
-- This module loads sub-modules and coordinates between them:
-- - kammi_house.lua: House placement, detection, spawn point
-- - dropped_backpack.lua: Death backpack creation and UI
-- - base_storage.lua: House interior inventory system
-- - base_upgrades.lua: Purchasable upgrades in the base UI
-- - holy_mountain_upgrades.lua: Holy Mountain upgrade statue + Base Portal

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
local RESPAWN_DELAY = 5.0  -- Seconds to hold E before respawning/reviving
local REVIVE_DISTANCE = 30  -- Pixels - how close a reviver needs to be
local death_state = {
    is_dead = false,
    death_time = 0,
    death_location = nil,  -- {x, y}
    
    -- Revival system - items held until respawn decision
    items_dropped = false,  -- Have we dropped wands/backpack yet?
    
    -- Self-respawn progress (holding E to respawn at base)
    self_respawn_hold_start = nil,  -- Frame when E was first held
    
    -- Being revived by another player
    reviver_peer_id = nil,  -- Who is reviving us
    revive_progress = 0,    -- 0.0 to 1.0
}

-- Reviver state (for alive players reviving others)
local revive_state = {
    target_peer_id = nil,   -- Who we're trying to revive
    hold_start = nil,       -- Frame when we started holding E
}

-- Track which players are currently downed (for all players to see)
local downed_players = {}  -- { [peer_id] = { x = x, y = y, name = name } }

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
-- UTILITY FUNCTIONS
-- ============================================================================

-- Clear all stains and status effects from an entity and its children
local function clear_all_stains(entity)
    if not entity or not EntityGetIsAlive(entity) then return end
    
    -- Clear stains on this entity using status_effects list
    if status_effects then
        local effect_data = EntityGetFirstComponentIncludingDisabled(entity, "StatusEffectDataComponent")
        if effect_data then
            for _, effect in pairs(status_effects) do
                EntityRemoveStainStatusEffect(entity, effect.id)
                EntityRemoveIngestionStatusEffect(entity, effect.id)
            end
        end
    end
    
    -- Also clear the visual stain data directly by toggling the component
    local stain_comp = EntityGetFirstComponentIncludingDisabled(entity, "SpriteStainsComponent")
    if stain_comp then
        -- Reset stain state by disabling and re-enabling the component
        EntitySetComponentIsEnabled(entity, stain_comp, false)
        EntitySetComponentIsEnabled(entity, stain_comp, true)
    end
    
    -- Recursively clear on children (cape, arm, etc.)
    local children = EntityGetAllChildren(entity) or {}
    for _, child in ipairs(children) do
        clear_all_stains(child)
    end
end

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
    death_state.items_dropped = false  -- Don't drop items yet - wait for respawn decision
    death_state.self_respawn_hold_start = nil
    death_state.reviver_peer_id = nil
    death_state.revive_progress = 0
    
    -- DON'T drop wands/backpack yet - hold them until player chooses to respawn
    -- If revived, they keep their items. If they self-respawn, items drop then.
    
    -- Disable item throwing/usage during death by disabling ItemComponent on all quick inventory items
    -- Items stay in inventory but can't be used/thrown (including Kammis - prevents accidental base relocation)
    disable_quick_inventory_items(player_entity)
    
    -- Broadcast that we're downed
    local my_name = ctx.my_player.name or "Player"
    rpc.player_downed(ctx.my_id, x, y, my_name)
    
    -- DON'T spawn ragdoll yet - only on self-respawn (not when revived)
    -- DON'T hide player - they stay visible but uncontrollable
    -- DON'T freeze position - let physics handle the fall
    
    -- === DOWNED STATE HANDLING ===
    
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
    
    -- 3. Clear all control inputs (but DON'T disable the component - that breaks InputIsKeyDown)
    -- We'll clear inputs every frame in on_world_update instead
    local controls = EntityGetFirstComponentIncludingDisabled(player_entity, "ControlsComponent")
    if controls then
        -- DON'T disable the component: ComponentSetValue2(controls, "enabled", false)
        -- Just clear the initial inputs - we'll keep clearing them every frame
        ComponentSetValue2(controls, "mButtonDownFire", false)
        ComponentSetValue2(controls, "mButtonDownFire2", false)
        ComponentSetValue2(controls, "mButtonFrameFire", 0)
        ComponentSetValue2(controls, "mButtonFrameFire2", 0)
        ComponentSetValue2(controls, "mButtonDownLeft", false)
        ComponentSetValue2(controls, "mButtonDownRight", false)
        ComponentSetValue2(controls, "mButtonDownUp", false)
        ComponentSetValue2(controls, "mButtonDownDown", false)
        ComponentSetValue2(controls, "mButtonDownJump", false)
        ComponentSetValue2(controls, "mButtonDownFly", false)
        ComponentSetValue2(controls, "mButtonDownKick", false)
        ComponentSetValue2(controls, "mButtonDownEat", false)
        ComponentSetValue2(controls, "mButtonDownThrow", false)
        ComponentSetValue2(controls, "mButtonDownRightClick", false)
    end
    
    -- 3b. Store the active item BEFORE clearing it (so we know what to show)
    local inventory2 = EntityGetFirstComponentIncludingDisabled(player_entity, "Inventory2Component")
    local active_item_entity = nil
    if inventory2 then
        active_item_entity = ComponentGetValue2(inventory2, "mActiveItem")
        if active_item_entity == 0 then active_item_entity = nil end
        -- Store for later reference
        death_state.active_item_when_died = active_item_entity
        -- Clear active item so it doesn't stick to player's hand position
        ComponentSetValue2(inventory2, "mActiveItem", 0)
        ComponentSetValue2(inventory2, "mActualActiveItem", 0)
    end
    
    -- 3b2. Disable InventoryGuiComponent to prevent hotkey item switching
    local inv_gui = EntityGetFirstComponentIncludingDisabled(player_entity, "InventoryGuiComponent")
    if inv_gui then
        EntitySetComponentIsEnabled(player_entity, inv_gui, false)
    end
    
    -- 3b3. Disable all wands' AbilityComponent to prevent firing
    -- AND hide all item sprites EXCEPT the one that was active when dying
    local children = EntityGetAllChildren(player_entity) or {}
    
    for _, child in ipairs(children) do
        if EntityGetName(child) == "inventory_quick" then
            local items = EntityGetAllChildren(child) or {}
            for _, item in ipairs(items) do
                -- Disable ability to prevent firing (always)
                local ability = EntityGetFirstComponentIncludingDisabled(item, "AbilityComponent")
                if ability then
                    EntitySetComponentIsEnabled(item, ability, false)
                end
                
                -- Hide all item sprites except the one that was active
                if item ~= active_item_entity then
                    -- Hide this item's sprites using tags
                    EntitySetComponentsWithTagEnabled(item, "enabled_in_hand", false)
                    EntitySetComponentsWithTagEnabled(item, "enabled_in_world", false)
                    EntitySetComponentsWithTagEnabled(item, "enabled_in_inventory", false)
                    
                    -- Also disable ANY SpriteComponent on the item
                    local sprites = EntityGetComponentIncludingDisabled(item, "SpriteComponent") or {}
                    for _, sprite in ipairs(sprites) do
                        EntitySetComponentIsEnabled(item, sprite, false)
                    end
                    
                    -- AND recursively disable SpriteComponents on children of the item (e.g. wand parts)
                    local item_children = EntityGetAllChildren(item) or {}
                    for _, item_child in ipairs(item_children) do
                        local child_sprites = EntityGetComponentIncludingDisabled(item_child, "SpriteComponent") or {}
                        for _, sprite in ipairs(child_sprites) do
                            EntitySetComponentIsEnabled(item_child, sprite, false)
                        end
                    end
                else
                     -- For the ACTIVE item, ensure it is visible in hand but NOT in inventory/world
                     EntitySetComponentsWithTagEnabled(item, "enabled_in_hand", true)
                     EntitySetComponentsWithTagEnabled(item, "enabled_in_world", false)
                     EntitySetComponentsWithTagEnabled(item, "enabled_in_inventory", false)
                end
            end
            break
        end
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
    
    -- 4. Clear all stains/status effects on death (blood, poison, fire, etc.)
    clear_all_stains(player_entity)
    
    -- Clear fire state
    if damage_model then
        ComponentSetValue2(damage_model, "mFireProbability", 0)
        ComponentSetValue2(damage_model, "mFireFramesLeft", 0)
        ComponentSetValue2(damage_model, "air_in_lungs", ComponentGetValue2(damage_model, "air_in_lungs_max"))
    end
    
    -- 5. Rotate player 90 degrees clockwise to look "fallen"
    -- Store original rotation so we can reset it
    death_state.original_rotation = 0  -- Default rotation is 0
    local rotation_rad = math.pi / 2  -- 90 degrees in radians
    EntitySetTransform(player_entity, x, y, rotation_rad, 1, 1)
    print("[Survival] Rotated player 90 degrees for downed state")
    
    -- 6. Hide the arm sprite (it looks weird rotated)
    local children = EntityGetAllChildren(player_entity) or {}
    for _, child in ipairs(children) do
        if EntityGetName(child) == "arm_r" or EntityHasTag(child, "player_arm_r") then
            local arm_sprites = EntityGetComponentIncludingDisabled(child, "SpriteComponent") or {}
            for _, sprite in ipairs(arm_sprites) do
                EntitySetComponentIsEnabled(child, sprite, false)
            end
            death_state.arm_entity = child
        end
    end
    
    -- Player stays visible and physics continues - they'll fall and land naturally
    -- No position freezing, no hiding, no ragdoll (yet)
    
    print("[Survival] Entered downed state - waiting for respawn or revival")
    GamePrint("You are down! Hold E to respawn, or wait for revival...")
    
    return true  -- We handled the death
end

function module.respawn_player()
    local player_entity = ctx.my_player.entity
    if not player_entity or not EntityGetIsAlive(player_entity) then
        return
    end
    
    print("[Survival] Respawning player at base...")
    
    -- Spawn ragdoll at current position (where player fell) for visual feedback
    local current_x, current_y = EntityGetTransform(player_entity)
    if current_x and current_y then
        LoadRagdoll("mods/quant.ew/files/system/player/tmp/" .. ctx.my_id .. "_ragdoll.txt", current_x, current_y)
    end
    
    -- 1. Controls are already enabled (we don't disable the component anymore)
    -- The downed state just clears inputs every frame, which stops when is_dead becomes false
    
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
    
    -- 1f. Re-enable InventoryGuiComponent (was disabled to prevent hotkey switching)
    local inv_gui = EntityGetFirstComponentIncludingDisabled(player_entity, "InventoryGuiComponent")
    if inv_gui then
        EntitySetComponentIsEnabled(player_entity, inv_gui, true)
    end
    
    -- 1g. Re-enable all wands' AbilityComponent and restore item sprites
    local children = EntityGetAllChildren(player_entity) or {}
    for _, child in ipairs(children) do
        if EntityGetName(child) == "inventory_quick" then
            local items = EntityGetAllChildren(child) or {}
            for _, item in ipairs(items) do
                -- Re-enable ability
                local ability = EntityGetFirstComponentIncludingDisabled(item, "AbilityComponent")
                if ability then
                    EntitySetComponentIsEnabled(item, ability, true)
                end
                -- Restore item sprites (set to inventory mode)
                EntitySetComponentsWithTagEnabled(item, "enabled_in_hand", false)
                EntitySetComponentsWithTagEnabled(item, "enabled_in_world", false)
                EntitySetComponentsWithTagEnabled(item, "enabled_in_inventory", true)
                -- Re-enable any directly disabled SpriteComponents
                local sprites = EntityGetComponentIncludingDisabled(item, "SpriteComponent") or {}
                for _, sprite in ipairs(sprites) do
                    EntitySetComponentIsEnabled(item, sprite, true)
                end
            end
        end
        -- Re-enable arm sprite that was hidden during downed state
        if EntityGetName(child) == "arm_r" or EntityHasTag(child, "player_arm_r") then
            local arm_sprites = EntityGetComponentIncludingDisabled(child, "SpriteComponent") or {}
            for _, sprite in ipairs(arm_sprites) do
                EntitySetComponentIsEnabled(child, sprite, true)
            end
        end
    end
    
    -- 2. Teleport to spawn point AND reset rotation to 0 (was rotated 90 degrees when downed)
    EntitySetTransform(player_entity, survival_state.spawn_point.x, survival_state.spawn_point.y, 0, 1, 1)
    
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
    
    -- 7. Fix inventory item sprites - disable "enabled_in_hand" on all inventory items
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
    death_state.items_dropped = false
    death_state.self_respawn_hold_start = nil
    death_state.reviver_peer_id = nil
    death_state.revive_progress = 0
end

-- Drop items at death location (called when self-respawning, NOT when revived)
local function drop_items_at_death_location()
    if death_state.items_dropped then return end
    if not death_state.death_location then return end
    
    local player_entity = ctx.my_player.entity
    local x, y = death_state.death_location.x, death_state.death_location.y
    
    -- Create dropped backpack with player's spells at death location
    if dropped_backpack then
        dropped_backpack.create_at_death(ctx.my_player, x, y)
    end
    
    -- Drop wands on ground
    drop_wands_at_location(player_entity, x, y)
    
    -- Clear spell inventory (spells are in the backpack now)
    clear_spell_inventory(player_entity)
    
    death_state.items_dropped = true
    print("[Survival] Dropped items at death location")
end

-- Revive player in place (called when another player revives us)
function module.revive_player_in_place()
    local player_entity = ctx.my_player.entity
    if not player_entity or not EntityGetIsAlive(player_entity) then
        return
    end
    
    print("[Survival] Being revived in place...")
    
    -- Get current position (where player fell/landed)
    local x, y = EntityGetTransform(player_entity)
    if not x or not y then
        x, y = death_state.death_location.x, death_state.death_location.y
    end
    
    -- 1. Controls are already enabled (we don't disable the component anymore)
    -- The downed state just clears inputs every frame, which stops when is_dead becomes false
    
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
    
    -- 1f. Re-enable InventoryGuiComponent (was disabled to prevent hotkey switching)
    local inv_gui = EntityGetFirstComponentIncludingDisabled(player_entity, "InventoryGuiComponent")
    if inv_gui then
        EntitySetComponentIsEnabled(player_entity, inv_gui, true)
    end
    
    -- 1g. Re-enable all wands' AbilityComponent and restore item sprites
    local children = EntityGetAllChildren(player_entity) or {}
    for _, child in ipairs(children) do
        if EntityGetName(child) == "inventory_quick" then
            local items = EntityGetAllChildren(child) or {}
            for _, item in ipairs(items) do
                -- Re-enable ability
                local ability = EntityGetFirstComponentIncludingDisabled(item, "AbilityComponent")
                if ability then
                    EntitySetComponentIsEnabled(item, ability, true)
                end
                -- Restore item sprites (set to inventory mode)
                EntitySetComponentsWithTagEnabled(item, "enabled_in_hand", false)
                EntitySetComponentsWithTagEnabled(item, "enabled_in_world", false)
                EntitySetComponentsWithTagEnabled(item, "enabled_in_inventory", true)
                -- Re-enable any directly disabled SpriteComponents
                local sprites = EntityGetComponentIncludingDisabled(item, "SpriteComponent") or {}
                for _, sprite in ipairs(sprites) do
                    EntitySetComponentIsEnabled(item, sprite, true)
                end
            end
        end
        -- Re-enable arm sprite that was hidden during downed state
        if EntityGetName(child) == "arm_r" or EntityHasTag(child, "player_arm_r") then
            local arm_sprites = EntityGetComponentIncludingDisabled(child, "SpriteComponent") or {}
            for _, sprite in ipairs(arm_sprites) do
                EntitySetComponentIsEnabled(child, sprite, true)
            end
        end
    end
    
    -- 2. Stay at current position but RESET ROTATION to 0 (was rotated 90 degrees when downed)
    EntitySetTransform(player_entity, x, y, 0, 1, 1)
    
    -- 3. Reset velocity
    local char_comp = EntityGetFirstComponentIncludingDisabled(player_entity, "CharacterDataComponent")
    if char_comp then
        ComponentSetValue2(char_comp, "mVelocity", 0, 0)
    end
    
    -- 4. Set health to HALF (revive penalty) and give brief spawn protection
    local damage_model = EntityGetFirstComponentIncludingDisabled(player_entity, "DamageModelComponent")
    if damage_model then
        local max_hp = ComponentGetValue2(damage_model, "max_hp")
        ComponentSetValue2(damage_model, "hp", max_hp * 0.5)  -- Half health on revive
        ComponentSetValue2(damage_model, "mInvincibilityFrames", 120) -- 2 seconds
        -- Clear any fire/stains
        ComponentSetValue2(damage_model, "mFireProbability", 0)
        ComponentSetValue2(damage_model, "mFireFramesLeft", 0)
        ComponentSetValue2(damage_model, "air_in_lungs", ComponentGetValue2(damage_model, "air_in_lungs_max"))
        -- Re-enable damage number display
        ComponentSetValue2(damage_model, "ui_report_damage", true)
    end
    
    -- 5. Restore player colors/cosmetics
    local cos = dofile_once("mods/quant.ew/files/system/player/player_cosmetics.lua")
    if cos then
        cos.player_color(player_entity)
        cos.player_cosmetics(player_entity)
    end
    
    -- 6. Restore player visuals
    restore_player_visuals(player_entity)
    
    -- 7. Fix inventory item sprites
    local children = EntityGetAllChildren(player_entity) or {}
    for _, child in ipairs(children) do
        if EntityGetName(child) == "inventory_quick" then
            local items = EntityGetAllChildren(child) or {}
            for _, item in ipairs(items) do
                EntitySetComponentsWithTagEnabled(item, "enabled_in_hand", false)
                EntitySetComponentsWithTagEnabled(item, "enabled_in_world", false)
                EntitySetComponentsWithTagEnabled(item, "enabled_in_inventory", true)
            end
            break
        end
    end
    
    -- Notify other players
    rpc.player_revived_complete(ctx.my_id, x, y)
    
    GamePrint("You were revived! (Half health)")
    print("[Survival] Revival complete - kept all items")
    
    -- Clear death state
    death_state.is_dead = false
    death_state.items_dropped = false
    death_state.self_respawn_hold_start = nil
    death_state.reviver_peer_id = nil
    death_state.revive_progress = 0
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
-- REVIVAL UI RENDERING
-- ============================================================================

local revival_gui = nil

local function render_revival_ui()
    -- Create GUI if needed
    if not revival_gui then
        revival_gui = GuiCreate()
    end
    GuiStartFrame(revival_gui)
    
    local screen_w, screen_h = GuiGetScreenDimensions(revival_gui)
    local center_x = screen_w / 2
    
    -- DOWNED PLAYER UI: Show "Hold E to Respawn" with progress bar
    if death_state.is_dead then
        local text = "Hold E to Respawn"
        local progress = 0
        
        if death_state.reviver_peer_id then
            -- Being revived by someone
            local reviver_data = ctx.players[death_state.reviver_peer_id]
            local reviver_name = reviver_data and reviver_data.name or "Player"
            text = "Being revived by " .. reviver_name .. "..."
            progress = death_state.revive_progress
        elseif death_state.self_respawn_hold_start then
            -- Holding E to self-respawn
            local hold_frames = GameGetFrameNum() - death_state.self_respawn_hold_start
            local required_frames = RESPAWN_DELAY * 60
            progress = math.min(1.0, hold_frames / required_frames)
        end
        
        -- Calculate dimensions
        local text_w, text_h = GuiGetTextDimensions(revival_gui, text)
        local bar_width = 100
        local bar_height = 6
        local total_width = math.max(text_w, bar_width) + 20
        local total_height = text_h + bar_height + 15
        
        -- Position at bottom center (like base prompt)
        local box_x = center_x - total_width / 2
        local box_y = screen_h - 70
        
        -- Draw background box
        GuiZSetForNextWidget(revival_gui, -50)
        GuiOptionsAddForNextWidget(revival_gui, 2)  -- NonInteractive
        GuiImageNinePiece(revival_gui, 10000, box_x, box_y, total_width, total_height, 1,
            "data/ui_gfx/decorations/9piece0_gray.png", "data/ui_gfx/decorations/9piece0_gray.png")
        
        -- Main text (centered in box)
        local text_x = center_x - text_w / 2
        local text_y = box_y + 5
        GuiZSetForNextWidget(revival_gui, -51)
        GuiOptionsAddForNextWidget(revival_gui, 2)  -- NonInteractive
        if death_state.reviver_peer_id then
            GuiColorSetForNextWidget(revival_gui, 0.5, 1, 0.5, 1)  -- Green when being revived
        else
            GuiColorSetForNextWidget(revival_gui, 1, 0.7, 0.7, 1)  -- Light red for respawn
        end
        GuiText(revival_gui, text_x, text_y, text)
        
        -- Progress bar background
        local bar_x = center_x - bar_width / 2
        local bar_y = text_y + text_h + 5
        
        -- Draw progress bar as text characters (simple but works)
        local bar_chars = 20
        local filled_chars = math.floor(bar_chars * progress)
        local empty_chars = bar_chars - filled_chars
        local bar_text = string.rep("|", filled_chars) .. string.rep(".", empty_chars)
        
        local bar_text_w, _ = GuiGetTextDimensions(revival_gui, bar_text)
        GuiZSetForNextWidget(revival_gui, -51)
        GuiOptionsAddForNextWidget(revival_gui, 2)  -- NonInteractive
        if death_state.reviver_peer_id then
            GuiColorSetForNextWidget(revival_gui, 0.3, 1, 0.3, 1)  -- Green for being revived
        else
            GuiColorSetForNextWidget(revival_gui, 1, 0.6, 0.2, 1)  -- Orange for self-respawn
        end
        GuiText(revival_gui, center_x - bar_text_w / 2, bar_y, bar_text)
        
        return  -- Don't show revive prompt if we're dead
    end
    
    -- ALIVE PLAYER UI: Show "Hold E to Revive" when near downed player
    if revive_state.target_peer_id then
        local target_data = downed_players[revive_state.target_peer_id]
        if target_data then
            local target_name = target_data.name or "Player"
            local text = "Hold E to Revive " .. target_name
            local progress = revive_state.progress or 0
            
            -- Calculate dimensions
            local text_w, text_h = GuiGetTextDimensions(revival_gui, text)
            local bar_width = 100
            local bar_height = 6
            local total_width = math.max(text_w, bar_width) + 20
            local total_height = text_h + bar_height + 15
            
            -- Position at bottom center
            local box_x = center_x - total_width / 2
            local box_y = screen_h - 70
            
            -- Draw background box
            GuiZSetForNextWidget(revival_gui, -50)
            GuiOptionsAddForNextWidget(revival_gui, 2)
            GuiImageNinePiece(revival_gui, 10010, box_x, box_y, total_width, total_height, 1,
                "data/ui_gfx/decorations/9piece0_gray.png", "data/ui_gfx/decorations/9piece0_gray.png")
            
            -- Main text
            local text_x = center_x - text_w / 2
            local text_y = box_y + 5
            GuiZSetForNextWidget(revival_gui, -51)
            GuiOptionsAddForNextWidget(revival_gui, 2)
            GuiColorSetForNextWidget(revival_gui, 0.5, 1, 0.5, 1)  -- Green
            GuiText(revival_gui, text_x, text_y, text)
            
            -- Progress bar as text
            local bar_x = center_x - bar_width / 2
            local bar_y = text_y + text_h + 5
            
            local bar_chars = 20
            local filled_chars = math.floor(bar_chars * progress)
            local empty_chars = bar_chars - filled_chars
            local bar_text = string.rep("|", filled_chars) .. string.rep(".", empty_chars)
            
            local bar_text_w, _ = GuiGetTextDimensions(revival_gui, bar_text)
            GuiZSetForNextWidget(revival_gui, -51)
            GuiOptionsAddForNextWidget(revival_gui, 2)
            GuiColorSetForNextWidget(revival_gui, 0.3, 1, 0.3, 1)  -- Green
            GuiText(revival_gui, center_x - bar_text_w / 2, bar_y, bar_text)
        end
    else
        -- Check if near a downed player but not actively reviving (just show prompt)
        if ctx.my_player and ctx.my_player.entity and EntityGetIsAlive(ctx.my_player.entity) then
            local px, py = EntityGetTransform(ctx.my_player.entity)
            if px and py then
                for peer_id, downed_data in pairs(downed_players) do
                    if peer_id ~= ctx.my_id then
                        local dx = px - downed_data.x
                        local dy = py - downed_data.y
                        local dist = math.sqrt(dx * dx + dy * dy)
                        if dist <= REVIVE_DISTANCE then
                            -- Show simple prompt (like base prompt)
                            local text = "Press E to Revive " .. (downed_data.name or "Player")
                            local text_w, text_h = GuiGetTextDimensions(revival_gui, text)
                            
                            local box_x = center_x - (text_w + 10) / 2
                            local box_y = screen_h - 60
                            
                            -- Background
                            GuiZSetForNextWidget(revival_gui, -50)
                            GuiOptionsAddForNextWidget(revival_gui, 2)
                            GuiImageNinePiece(revival_gui, 10020, box_x, box_y, text_w + 10, text_h + 6, 1,
                                "data/ui_gfx/decorations/9piece0_gray.png", "data/ui_gfx/decorations/9piece0_gray.png")
                            
                            -- Text
                            GuiZSetForNextWidget(revival_gui, -51)
                            GuiOptionsAddForNextWidget(revival_gui, 2)
                            GuiText(revival_gui, box_x + 5, box_y + 3, text)
                            break
                        end
                    end
                end
            end
        end
    end
end

-- ============================================================================
-- WORLD UPDATE
-- ============================================================================

function module.on_world_update()
    -- Handle downed state (waiting for respawn or revival)
    if death_state.is_dead then
        local current_frame = GameGetFrameNum()
        
        -- DON'T freeze position - let physics handle it naturally
        -- Player will fall and land where they die
        -- Update death_location to track where player ends up (for reviver proximity check)
        if ctx.my_player and ctx.my_player.entity then
            local px, py, rotation = EntityGetTransform(ctx.my_player.entity)
            if px and py then
                death_state.death_location = { x = px, y = py }
                
                -- Maintain 90 degree rotation while downed (physics might reset it)
                local target_rotation = math.pi / 2  -- 90 degrees
                if math.abs(rotation - target_rotation) > 0.01 then
                    EntitySetTransform(ctx.my_player.entity, px, py, target_rotation, 1, 1)
                end
                
                -- Update other players about our position periodically (every 30 frames)
                if current_frame % 30 == 0 then
                    rpc.update_downed_position(ctx.my_id, px, py)
                end
            end
            
            -- CONTINUOUSLY clear all movement/action inputs while downed
            -- This prevents the player from moving, firing, etc. but keeps InputIsKeyDown working
            local controls = EntityGetFirstComponentIncludingDisabled(ctx.my_player.entity, "ControlsComponent")
            if controls then
                ComponentSetValue2(controls, "mButtonDownFire", false)
                ComponentSetValue2(controls, "mButtonDownFire2", false)
                ComponentSetValue2(controls, "mButtonFrameFire", 0)
                ComponentSetValue2(controls, "mButtonFrameFire2", 0)
                ComponentSetValue2(controls, "mButtonDownLeft", false)
                ComponentSetValue2(controls, "mButtonDownRight", false)
                ComponentSetValue2(controls, "mButtonDownUp", false)
                ComponentSetValue2(controls, "mButtonDownDown", false)
                ComponentSetValue2(controls, "mButtonDownJump", false)
                ComponentSetValue2(controls, "mButtonDownFly", false)
                ComponentSetValue2(controls, "mButtonDownKick", false)
                ComponentSetValue2(controls, "mButtonDownEat", false)
                ComponentSetValue2(controls, "mButtonDownThrow", false)
                ComponentSetValue2(controls, "mButtonDownRightClick", false)
            end
        end
        
        -- Check if being revived by another player
        if death_state.reviver_peer_id then
            -- Being revived - show progress (handled by reviver's RPC updates)
            -- Revival completion is handled by RPC
            render_revival_ui()  -- Still need to render UI!
            return
        end
        
        -- Check if player is holding E to self-respawn
        -- Use simple hold logic: if key is down, we are holding. If not, we reset.
        local e_held = InputIsKeyDown(18)
        
        -- Also check mButtonDownInteract from controls as backup
        local controls = EntityGetFirstComponentIncludingDisabled(ctx.my_player.entity, "ControlsComponent")
        local interact_button = false
        if controls then
            interact_button = ComponentGetValue2(controls, "mButtonDownInteract")
        end
        
        -- Use either method
        local is_holding = e_held or interact_button
        
        if is_holding then
            -- Start tracking if not already
            if not death_state.self_respawn_hold_start then
                death_state.self_respawn_hold_start = current_frame
            end
            
            -- Calculate progress
            local hold_frames = current_frame - death_state.self_respawn_hold_start
            local required_frames = RESPAWN_DELAY * 60
            local progress = hold_frames / required_frames
            
            if progress >= 1.0 then
                -- Self-respawn complete - drop items and respawn at base
                drop_items_at_death_location()
                module.respawn_player()
                return
            end
        else
            -- Not holding E
            if death_state.self_respawn_hold_start then
                death_state.self_respawn_hold_start = nil
            end
        end
        
        -- Render the downed UI and return (skip other updates while dead)
        render_revival_ui()
        return
    end
    
    -- ALIVE PLAYER: Check for nearby downed players to revive
    if ctx.my_player and ctx.my_player.entity and EntityGetIsAlive(ctx.my_player.entity) then
        local px, py = EntityGetTransform(ctx.my_player.entity)
        if px and py then
            -- Find nearest downed player within revive distance
            local nearest_downed = nil
            local nearest_dist = REVIVE_DISTANCE + 1
            
            for peer_id, downed_data in pairs(downed_players) do
                if peer_id ~= ctx.my_id then
                    local dx = px - downed_data.x
                    local dy = py - downed_data.y
                    local dist = math.sqrt(dx * dx + dy * dy)
                    if dist < nearest_dist then
                        nearest_dist = dist
                        nearest_downed = { peer_id = peer_id, data = downed_data }
                    end
                end
            end
            
            if nearest_downed and nearest_dist <= REVIVE_DISTANCE then
                -- Near a downed player - check if holding E
                -- Use robust check: InputIsKeyDown(18) OR mButtonDownInteract
                local e_input = InputIsKeyDown(18)
                local controls = EntityGetFirstComponentIncludingDisabled(ctx.my_player.entity, "ControlsComponent")
                local interact_btn = false
                if controls then
                    interact_btn = ComponentGetValue2(controls, "mButtonDownInteract")
                end
                local is_holding = e_input or interact_btn
                
                if is_holding then
                    -- Start or continue reviving
                    if revive_state.target_peer_id ~= nearest_downed.peer_id then
                        -- Started reviving a new target
                        revive_state.target_peer_id = nearest_downed.peer_id
                        revive_state.hold_start = GameGetFrameNum()
                        rpc.revive_start(nearest_downed.peer_id)
                    end
                    
                    local hold_frames = GameGetFrameNum() - revive_state.hold_start
                    local required_frames = RESPAWN_DELAY * 60
                    revive_state.progress = hold_frames / required_frames
                    
                    if revive_state.progress >= 1.0 then
                        -- Revival complete!
                        rpc.revive_complete(nearest_downed.peer_id)
                        revive_state.target_peer_id = nil
                        revive_state.hold_start = nil
                        revive_state.progress = 0
                    end
                else
                    -- Released E - cancel revival
                    if revive_state.target_peer_id then
                        rpc.revive_cancel(revive_state.target_peer_id)
                        revive_state.target_peer_id = nil
                        revive_state.hold_start = nil
                        revive_state.progress = 0
                    end
                end
            else
                -- Not near any downed player - cancel any ongoing revival
                if revive_state.target_peer_id then
                    rpc.revive_cancel(revive_state.target_peer_id)
                    revive_state.target_peer_id = nil
                    revive_state.hold_start = nil
                    revive_state.progress = 0
                end
            end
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
    
    -- Render revival UI (downed state or revive prompt)
    render_revival_ui()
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
        -- Remove from downed players list
        downed_players[peer_id] = nil
    end
end

-- ============================================================================
-- REVIVAL SYSTEM RPC
-- ============================================================================

-- Broadcast when a player goes down
rpc.opts_reliable()
rpc.opts_everywhere()
function rpc.player_downed(peer_id, x, y, player_name)
    -- Track this player as downed
    downed_players[peer_id] = { x = x, y = y, name = player_name }
    
    if peer_id ~= ctx.my_id then
        GamePrint((player_name or "Player") .. " is down!")
        print("[Survival] Player " .. peer_id .. " is downed at " .. x .. ", " .. y)
    end
end

-- Update downed player position (as they fall/move)
rpc.opts_everywhere()
function rpc.update_downed_position(peer_id, x, y)
    if downed_players[peer_id] then
        downed_players[peer_id].x = x
        downed_players[peer_id].y = y
    end
end

-- Reviver started holding E on a downed player
rpc.opts_reliable()
function rpc.revive_start(target_peer_id)
    if target_peer_id == ctx.my_id and death_state.is_dead then
        -- Someone is starting to revive me
        death_state.reviver_peer_id = ctx.rpc_peer_id
        death_state.revive_progress = 0
        local reviver_data = ctx.players[ctx.rpc_peer_id]
        local reviver_name = reviver_data and reviver_data.name or "Player"
        GamePrint(reviver_name .. " is reviving you...")
        print("[Survival] Being revived by " .. ctx.rpc_peer_id)
    end
end

-- Reviver released E before completion
rpc.opts_reliable()
function rpc.revive_cancel(target_peer_id)
    if target_peer_id == ctx.my_id and death_state.is_dead then
        -- Revival was cancelled
        if death_state.reviver_peer_id == ctx.rpc_peer_id then
            death_state.reviver_peer_id = nil
            death_state.revive_progress = 0
            GamePrint("Revival cancelled")
            print("[Survival] Revival cancelled by " .. ctx.rpc_peer_id)
        end
    end
end

-- Revival completed successfully
rpc.opts_reliable()
function rpc.revive_complete(target_peer_id)
    if target_peer_id == ctx.my_id and death_state.is_dead then
        -- I'm being revived!
        local reviver_data = ctx.players[ctx.rpc_peer_id]
        local reviver_name = reviver_data and reviver_data.name or "Player"
        GamePrint("Revived by " .. reviver_name .. "!")
        print("[Survival] Revived by " .. ctx.rpc_peer_id)
        
        -- Perform the revival
        module.revive_player_in_place()
    end
end

-- Notify others that revival is complete (for cleanup)
rpc.opts_reliable()
rpc.opts_everywhere()
function rpc.player_revived_complete(peer_id, x, y)
    -- Remove from downed players list
    downed_players[peer_id] = nil
    
    if peer_id ~= ctx.my_id then
        local player_data = ctx.players[peer_id]
        if player_data then
            GamePrint((player_data.name or "Player") .. " was revived!")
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
