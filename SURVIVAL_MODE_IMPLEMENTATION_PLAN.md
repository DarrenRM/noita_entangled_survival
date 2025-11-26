# Noita Entangled Worlds - Survival Mode Implementation Plan

## Current Status (Updated: Nov 26, 2025)

### ✅ Completed
- [x] **Proxy Launcher** - Survival Mode checkbox added to settings UI
- [x] **Proxy Build** - Successfully compiling from v1.6.2 tagged release
- [x] **ewext.dll Build** - 32-bit build working, matches proxy
- [x] **Lua System Structure** - `survival.lua` and sub-modules created
- [x] **init.lua Integration** - Conditional loading of survival system
- [x] **Entity XMLs** - Dropped backpack entity definition
- [x] **Development Environment** - Rust, CMake, 32-bit target configured
- [x] **Kammi Entity** - Found correct path: `data/entities/items/pickup/safe_haven.xml`
- [x] **Kammi Spawning** - Player spawns with Kammi item in inventory
- [x] **Kammi House Physical Doors** - Indestructible walls with destructible doorways
- [x] **Dropped Backpack** - 6x6 UI, death handling, spell serialization working
- [x] **Indestructible House** - Custom material (500k HP), modified PNG with door openings
- [x] **Base Storage System** - Deposit/withdraw items, potions with material persistence
- [x] **Death System** - 5-second delay, sprite alpha fade, respawn at base
- [x] **Network Sync** - RPC for house placement, backpacks, storage sync
- [x] **Persistence** - Save Kammi location, storage, and backpacks across game sessions
- [x] **Default Spawn** - Use game starting location (227, -85) if no Kammi placed
- [x] **Starter Spells** - Base gets 3 random spells (80% tier 0, 20% tier 1) on first placement
- [x] **Spell Tooltips** - Basic info (name, description, type, mana, uses)
- [x] **Potion Handling** - Material type and amount preserved in storage
- [x] **Base Upgrades UI** - 2x2 upgrade grid in base storage UI
- [x] **Relocate Base Upgrade** - Purchase to get new Kammi for relocation
- [x] **Holy Mountain Upgrades** - Castle statue spawns in Holy Mountains with upgrade shop
- [x] **Late Joiner Sync** - Non-host players request full state from host on join
- [x] **Wand Firing Fix** - Fixed `enabled_in_hand` tag issue after respawn
- [x] **Multiple Kammi Tracking** - All purchased Kammis properly tracked for relocation
- [x] **Inventory Full Check** - Kammi only goes in item slots (4-7), prevents overflow
- [x] **Holy Mountain Deposit Zone** - Configurable zone to the left of statue for item deposits
- [x] **Stain Clearing** - Recursive clearing of stains on player and children (cape) on death/respawn
- [x] **Death Visual Hiding** - Player fully invisible (alpha=0) during death countdown
- [x] **Damage Number Suppression** - `ui_report_damage` disabled during death
- [x] **Side-by-Side UI** - Base storage and dropped backpack UIs position side-by-side when both open
- [x] **Multi-Item Take** - UI stays open after taking items, allowing multiple withdrawals
- [x] **Empty Backpack Cleanup** - Periodic cleanup removes orphaned empty backpack entities
- [x] **Centralized Inventory Utility** - New `inventory_util.lua` module for robust inventory management
- [x] **Polymorph Immunity** - Player cannot be polymorphed during death countdown
- [x] **Quick Inventory Retention** - Items in quick slots (potions, Kammis) retained through death
- [x] **Full Health Respawn** - Player respawns with full HP instead of 50%
- [x] **E Prompt Priority System** - Vanilla pickups > Dropped backpacks > Base inventory
- [x] **Cape Death Fix** - Cape entity killed on death to prevent floating/stained cape issues

### 📋 Not Started
- [ ] **Polish** - Better sprites, sounds, balance
- [ ] **More Upgrades** - Expand storage, healing aura, etc.

### Key Discoveries
- **Kammi = safe_haven**: The Kammi item is `data/entities/items/pickup/safe_haven.xml` in game files
- **Must use tagged release**: Master branch code differs from releases; use `v1.6.2` tag
- **ewext + proxy must match**: Both built from same source to avoid protocol errors
- **steam_api64.dll matters**: Must use the DLL from the same release
- **PixelSceneComponent**: Used to place materials into the world from PNG files
- **wang_color**: Material colors in PNG map to materials via this property in materials.xml
- **Zone-based interaction**: Interior zones trigger inventory prompt
- **Physical doors preferred**: Removed teleport system, using destructible doorways instead
- **EntityGetFilename quirk**: Returns parent entity's XML for inventory items, need custom getter
- **Potion materials**: Use `GetMaterialInventoryMainMaterial()` and `AddMaterialInventoryMaterial()`
- **Spell tiering**: `spawn_level` field in gun_actions.lua determines tier (0=Mines, 1=Coal Pits, etc.)
- **Second Kammi**: If player finds another Kammi, it spawns as vanilla (not survival base)
- **Host is authoritative**: All persistence done by host, late joiners sync from host
- **GID for backpacks**: Global ID (peer_id + frame) used to track backpacks across clients
- **Wand enabled_in_hand**: Must be enabled for active wand to fire; game manages this on weapon swap
- **Holy Mountain detection**: Scan for `temple_statue_01` entities to find HM locations
- **rock_box2d material**: Used by Holy Mountain props, has 30k HP
- **Quick inventory slots**: Slots 0-3 are for wands, slots 4-7 are for items (Kammi is an item)
- **SpriteStainsComponent**: Visual stains separate from status effects, need to reset component
- **VerletPhysicsComponent**: Used by cape, must disable to hide cape during death
- **ui_report_damage**: DamageModelComponent field to suppress damage number display
- **Side-by-side UI**: Check if other UI is open and offset panel_x accordingly
- **Noita inventory structure**: All single rows - inventory_quick (8 slots: 4 wands + 4 items), inventory_full (16 spell slots)
- **Wand detection**: Use `AbilityComponent.use_gun_script == true` to identify wands (not just "wand" tag)
- **Item count vs slot check**: Must count actual items by type, not just check slot occupancy
- **Cape entity**: Child entity named "cape" with `VerletPhysicsComponent` - no SpriteComponent, renders via cloth physics
- **Cape stains**: Stains stored in `VerletPhysicsComponent.colors` array, not `SpriteStainsComponent`
- **Cape visibility**: Setting sprite alpha doesn't work on cape (no SpriteComponent)
- **Cape death handling**: Must kill cape every frame during death (player_sync.lua recreates it if missing), then manually recreate fresh cape on respawn using `mods/quant.ew/files/system/player/tmp/{peer_id}_cape.xml`
- **Vanilla death vs survival death**: Vanilla kills player entity (cape destroyed as child), survival keeps player alive but hidden (cape persists unless explicitly killed)
- **E prompt priority**: Vanilla items (25px radius) > dropped backpacks > base inventory to avoid overlapping prompts
- **Polymorph immunity**: Use `effect_protection_polymorph.xml` game effect during death countdown
- **Quick inventory items**: Disable `ItemComponent` and `AbilityComponent` during death to prevent use/drop

---

## Overview

This document outlines the comprehensive plan for adding a "Survival Mode" to the Noita Entangled Worlds multiplayer mod. The survival mode transforms the roguelike multiplayer experience into a persistent survival game with:

1. **Kammi House** (called `safe_haven` in game files) - An indestructible base with physical doorways
2. **Dropped Backpack System** - Drop items on death, respawn at base
3. **Base Storage** - Shared 6x6 inventory inside the house
4. **Base Upgrades** - Purchasable upgrades (Relocate Base, etc.)
5. **Holy Mountain Upgrades** - Upgrade shop statue in Holy Mountains
6. **Launcher Integration** - Toggle survival mode in proxy settings

---

## Network Sync Architecture

### Host Authority Model
The **host is authoritative** for all persistent state:
- Base storage items
- Dropped backpack contents
- House location

### Sync Flow
```
Player Action (any client)
    │
    ▼
Local State Update ──► RPC to all players
    │                       │
    ▼                       ▼
If Host: Save to      Other clients:
GlobalsSetValue()     Update local state
```

### Late Joiner Sync
When a non-host player joins:
1. `on_local_player_spawn()` is called
2. Non-host calls `request_sync_from_host()` for storage and backpacks
3. Host responds with `sync_full_storage()` and `dropped_backpack_created()` for each backpack

### Persistence (Globals)
| Key | Description |
|-----|-------------|
| `survival_house_placed` | "1" if house placed |
| `survival_house_x` | House X coordinate |
| `survival_house_y` | House Y coordinate |
| `survival_base_storage` | Serialized item data (pipe/semicolon delimited) |
| `survival_dropped_backpacks` | Serialized backpack data (tilde/### delimited) |
| `survival_dropped_backpacks_next_gid` | Next GID counter |

### Backpack Global ID (GID)
Each dropped backpack has a unique GID: `{peer_id}_{frame_num}`
- Used to identify backpacks across clients (entity IDs differ per client)
- Stored in `VariableStorageComponent` on the entity
- Used in RPCs for spell removal and backpack destruction

---

## Architecture Overview

### Codebase Structure

```
noita_entangled_worlds-master/
├── noita-proxy/           # Rust proxy launcher (UI, networking, settings)
│   ├── src/
│   │   ├── lib.rs         # Main app, GameSettings, DefaultSettings
│   │   ├── net/
│   │   │   ├── proxy_opt.rs   # Settings passed to Lua mod
│   │   │   └── ...
│   └── Cargo.toml
├── quant.ew/              # Lua mod (in-game logic)
│   ├── init.lua           # Main initialization, loads systems
│   ├── settings.lua       # In-game settings UI
│   └── files/
│       ├── core/          # Core utilities (ctx, net, util, etc.)
│       ├── system/        # Feature modules (damage, local_health, etc.)
│       │   └── survival/  # Survival mode system
│       │       ├── survival.lua           # Main coordinator
│       │       ├── kammi_house.lua        # House placement, zones, relocation
│       │       ├── dropped_backpack.lua   # Death backpack, spell UI
│       │       ├── base_storage.lua       # Base inventory, deposit/withdraw
│       │       ├── base_upgrades.lua      # Base upgrade definitions
│       │       ├── holy_mountain_upgrades.lua  # HM statue shop
│       │       ├── entities/              # XML entity definitions
│       │       ├── scripts/               # Lua scripts for entities
│       │       ├── biome_impl/            # PNG pixel scenes
│       │       └── materials/             # Custom materials XML
│       └── lib/           # Helper libraries
└── ewext/                 # Native Rust extension for Noita
```

### Survival Module Structure

| Module | Purpose | Key Functions |
|--------|---------|---------------|
| `survival.lua` | Main coordinator | `on_late_init`, `on_local_player_spawn`, `on_world_update`, `handle_player_death`, `respawn_player` |
| `kammi_house.lua` | House system | `give_to_player`, `register_house`, `relocate_base`, `check_proximity_and_prompt` |
| `dropped_backpack.lua` | Death backpacks | `create_at_death`, `open`, `take_spell`, `take_all`, persistence |
| `base_storage.lua` | Base inventory | `check_for_deposits`, `take_item`, `generate_starter_spells`, persistence |
| `base_upgrades.lua` | Base upgrades | `purchase`, `execute_upgrade`, `render_upgrades_grid` |
| `holy_mountain_upgrades.lua` | HM shop | `scan_and_spawn_upgrade_statues`, `check_interaction`, `render_upgrade_ui` |
| `inventory_util.lua` | Inventory utilities | `count_quick_inventory`, `find_empty_item_slot`, `find_empty_spell_slot`, `can_receive_item` |

### Settings Flow

```
Proxy Launcher (Rust)           Noita Mod (Lua)
─────────────────────           ───────────────
GameSettings                    ctx.proxy_opt
    │                               ▲
    ▼                               │
DefaultSettings ───► proxy_opt ────►│
                     (net.rs)       │
```

---

## Phase 1: Proxy Launcher - Survival Mode Toggle

### Files to Modify

**`noita-proxy/src/lib.rs`**

1. Add `survival_mode: Option<bool>` to `GameSettings` struct (line ~161)
2. Add `survival_mode: bool` to `DefaultSettings` struct (line ~582)
3. Add UI checkbox in `GameSettings::show_editor()` method (around line ~500)

```rust
// In GameSettings struct
pub struct GameSettings {
    // ... existing fields ...
    survival_mode: Option<bool>,       // NEW
}

// In DefaultSettings
pub struct DefaultSettings {
    // ... existing fields ...
    survival_mode: bool,               // NEW: default false
}

// In DefaultSettings::default()
impl Default for DefaultSettings {
    fn default() -> Self {
        DefaultSettings {
            // ... existing fields ...
            survival_mode: false,
        }
    }
}
```

**`noita-proxy/src/net.rs`** (around line ~958)

Add to the settings write section:
```rust
state.try_ws_write_option("survival_mode", settings.survival_mode.unwrap_or(def.survival_mode));
```

**`noita-proxy/assets/lang/en-US/main.ftl`**

Add translation strings:
```ftl
Survival-mode = Survival Mode
survival_mode_desc = Enables survival features: Kammi base, backpack on death, storage chests
```

### UI Location

In the settings editor, add after the game mode selection:
```rust
{
    let mut temp = game_settings.survival_mode.unwrap_or(def.survival_mode);
    if ui.checkbox(&mut temp, tr("Survival-mode")).changed() {
        game_settings.survival_mode = Some(temp)
    }
    ui.label(tr("survival_mode_desc"));
}
```

---

## Phase 2: Lua Mod - Survival System Module

### Create New Directory Structure

```
quant.ew/files/system/survival/
├── survival.lua                # Main survival module
├── kammi_house.lua             # House detection and entry/exit system
├── dropped_backpack.lua        # Dropped backpack system (on death)
├── dropped_backpack_interact.lua  # Interaction script for dropped backpack
├── storage_chest.lua           # Placeable chests
├── chest_interact.lua          # Interaction script for placed chests
├── chest_place.lua             # Script for placing chest item
└── entities/
    ├── dropped_backpack.xml    # Dropped backpack entity (uses data/buildings_gfx/stash.png)
    ├── storage_chest.xml       # Placed chest entity (uses data/buildings_gfx/chest_random.png)
    └── chest_item.xml          # Chest item that can be carried and placed
```

### Game Assets Used

We leverage existing Noita game assets (found in `data/` folder, documented in noitadata repo):

| Asset | Path | Usage |
|-------|------|-------|
| Stash | `data/buildings_gfx/stash.png` | Dropped backpack sprite |
| Chest | `data/buildings_gfx/chest_random.png` | Storage chest sprite |
| Kammi | `data/entities/items/pickup/safe_haven.xml` | House item (called "safe_haven" in code) |

**Resource:** [NathanSnail/noitadata](https://github.com/NathanSnail/noitadata) - Game data files including sprites

### Module Registration

**`quant.ew/init.lua`** - Add to `load_modules()`:

```lua
-- Around line 73, after game_mode checks
if ctx.proxy_opt.survival_mode then
    ctx.load_system("survival")
end
```

---

## Understanding PixelSceneComponent and Materials

The Kammi house (and similar structures) use **PixelSceneComponent** which loads a PNG image and converts pixel colors to in-game materials.

### How PixelSceneComponent Works

```xml
<PixelSceneComponent
    pixel_scene="data/biome_impl/safe_haven.png"           <!-- Material layout -->
    pixel_scene_visual="data/biome_impl/safe_haven_visual.png"  <!-- Visual texture -->
    pixel_scene_background="data/biome_impl/safe_haven_background.png"  <!-- Background -->
    offset_x="-80"
    offset_y="-60"
/>
```

- **pixel_scene** (materials PNG): Each pixel color maps to a material via `wang_color`
- **pixel_scene_visual**: Decorative overlay texture
- **pixel_scene_background**: Background layer

### Making Structures Indestructible

**Option 1: Use existing indestructible materials**

Change the pixel colors in your materials PNG to match high-HP materials:

| Material | wang_color (ARGB) | HP | Notes |
|----------|-------------------|-----|-------|
| `rock_magic_gate` | `ffab3344` | 400,000 | Highest HP in game |
| `rock_hard` | `ff003344` | 200,000 | Very durable |
| `templebrickdark_static` | `ff5B5047` | 200,000 | Temple walls |
| `steel_static` | `ff404041` | 100,000 | Metal |
| `templebrick_static` | `ff786C42` | 100,000 | Standard temple |

**Option 2: Create custom indestructible material**

Use `ModMaterialsFileAdd()` to append a custom material:

```lua
-- In init.lua or survival.lua
ModMaterialsFileAdd("mods/quant.ew/files/system/survival/materials_survival.xml")
```

```xml
<!-- materials_survival.xml -->
<Materials>
  <CellDataChild
    _parent="templebrick_static"
    _inherit_reactions="1"
    name="survival_wall"
    wang_color="ffFF00FF"
    hp="999999999"
    durability="100"
    tags="[static],[solid],[indestructible]"
  >
    <Graphics texture_file="data/materials_gfx/templebrick.png" color="ffFF00FF"/>
  </CellDataChild>
</Materials>
```

Then use `ffFF00FF` (magenta) in your materials PNG for indestructible walls.

**Option 3: Modify safe_haven.png directly**

Copy `data/biome_impl/safe_haven.png`, edit the wall pixels to use `rock_magic_gate` color (`#ab3344`), and load the modified version.

---

## Phase 3: Kammi House Implementation

### Concept

- Host receives the actual Kammi item from the game on spawn
- When thrown/placed, the game spawns its complete house structure
- Players press **E near the house** to enter (teleport inside)
- Players press **E while inside** to exit (teleport to entrance)
- No custom door sprite needed - uses teleportation instead
- Serves as respawn point for all players

### Using the Game's Kammi Item

Instead of creating a custom house, we leverage the game's existing Kammi item:
- Path: `data/entities/items/pickup/safe_haven.xml` (Kammi = "safe_haven" in code)
- When thrown, Kammi spawns a complete building structure via `safe_haven_building.xml`
- We detect when this happens and register the house position

### Entry/Exit System

**Simplified approach using teleportation:**

```lua
-- kammi_house.lua
local house_state = {
    placed = false,
    entity = nil,
    position = nil,       -- {x, y} - house center
    exterior_pos = nil,   -- {x, y} - entrance (outside)
    interior_pos = nil,   -- {x, y} - inside the house
    player_inside = false,
}

local INTERACT_RADIUS = 50

function kammi_house.check_interaction()
    -- Check if E key pressed
    if not InputIsKeyJustDown(18) then  -- E key
        return
    end
    
    local px, py = EntityGetTransform(ctx.my_player.entity)
    
    if house_state.player_inside then
        -- Player is inside - check if near exit point to leave
        local dist = get_distance(px, py, house_state.interior_pos)
        if dist < INTERACT_RADIUS then
            kammi_house.exit_house()
        end
    else
        -- Player is outside - check if near house to enter
        local dist = get_distance(px, py, house_state.position)
        if dist < INTERACT_RADIUS then
            kammi_house.enter_house()
        end
    end
end

function kammi_house.enter_house()
    EntitySetTransform(ctx.my_player.entity, 
        house_state.interior_pos.x, house_state.interior_pos.y)
    house_state.player_inside = true
    GamePrint("Entered base. Press E to exit.")
end

function kammi_house.exit_house()
    EntitySetTransform(ctx.my_player.entity, 
        house_state.exterior_pos.x, house_state.exterior_pos.y)
    house_state.player_inside = false
    GamePrint("Exited base.")
end
```

### House Detection

When the Kammi item is used, the game spawns building entities. We detect this:

```lua
function kammi_house.check_for_placed_house()
    if house_state.placed then return end
    
    -- Look for Kammi building entities
    local buildings = EntityGetWithTag("yourshop_house") or {}
    local teleport_targets = EntityGetWithTag("yourshop_teleport") or {}
    
    -- If found, register the house position
    if #buildings > 0 or #teleport_targets > 0 then
        local house = buildings[1] or teleport_targets[1]
        local hx, hy = EntityGetTransform(house)
        kammi_house.register_house(hx, hy, house)
    end
end
```

### House Indestructibility

The game's Kammi house already has solid walls. The structure is:
- Built with game materials that have physics properties
- We can optionally add `cell_stationary_box` or similar indestructible materials
- The important thing is the respawn point and teleport system work

---

## Phase 4: Dropped Backpack Death System

### Current Death Flow (local_health.lua)

```
Player HP <= 0
    ↓
player_died() called
    ↓
Polymorphs into "notplayer" enemy
    ↓
Teammates must kill to revive
```

### New Survival Death Flow

```
Player HP <= 0
    ↓
survival_handle_death() called (hooks into local_health.lua)
    ↓
1. Check if Survival Mode is enabled
2. Spawn ragdoll at death location (visual death)
3. Enter "Dead State" (Invulnerability & Invisibility):
   - Restore HP to max (prevents engine death)
   - Disable DamageModelComponent (stops all damage)
   - Recursively disable all SpriteComponents (hides player + hats/capes)
   - Disable ControlsComponent, HitboxComponent, GenomeDataComponent
   - Reset velocity to 0
4. Create dropped backpack with spells
5. Drop wands on ground (explicitly enable Physics/Sprites)
6. Display "Respawning in 5s..." countdown
7. Wait 5 seconds
    ↓
Respawn:
1. Teleport to Kammi house
2. Restore state:
   - Recursively enable all SpriteComponents
   - Iterate and enable all Controls/Hitbox/Genome components
   - Re-enable DamageModelComponent
3. Cleanup Entity:
   - Remove temporary effects (GameEffectComponent, LifetimeComponent) to fix visual artifacts (mushrooms, crowns)
   - Clear stains and fire status
4. Set HP to 50% (and short invulnerability buffer)
5. Give starter loadout (2 wands from vanilla lists)
6. Set active item to first wand
7. Sync across network
```

### Modifications to `local_health.lua`

To ensure complete separation of concerns and prevent the default "ghost" logic from running:

1.  **Hook Entry**: Checked `ctx.proxy_opt.survival_mode` at the start of `player_died`.
2.  **Ghost Bypass**: Forced an immediate `return` if survival mode is active, ensuring the code that loads `poly_effect.xml` (ghost transformation) is unreachable.
3.  **Game Over Disable**: Wrapped the multiplayer Game Over trigger in `if not survival_mode`, allowing the game to continue while the player waits for respawn.

### Dropped Backpack Entity

**Uses game's stash sprite:** `data/buildings_gfx/stash.png`

**`quant.ew/files/system/survival/entities/dropped_backpack.xml`**

```xml
<Entity tags="survival_dropped_backpack,interactable,item_physics">
    <!-- Uses the stash sprite from game assets (see noitadata repo) -->
    <SpriteComponent
        image_file="data/buildings_gfx/stash.png"
        z_index="10"
    />
    
    <PhysicsBodyComponent
        _tags="enabled_in_world"
        allow_sleep="1"
        auto_clean="0"
    />
    
    <ItemComponent
        item_name="$survival_dropped_backpack"
        custom_pickup_string="$survival_open_dropped_backpack"
        play_pick_sound="0"
    />
    
    <VariableStorageComponent
        name="spell_data"
        value_string=""
    />
    
    <VariableStorageComponent
        name="owner_peer_id"
        value_string=""
    />
    
    <LuaComponent
        script_item_picked_up="mods/quant.ew/files/system/survival/dropped_backpack_interact.lua"
    />
    
    <CollisionTriggerComponent
        width="20"
        height="20"
        radius="20"
        required_tag="ew_peer"
    />
</Entity>
```

### Dropped Backpack Lua Logic

```lua
-- dropped_backpack.lua
local bitser = dofile_once("mods/quant.ew/files/lib/bitser.lua")
local rpc = net.new_rpc_namespace()

local dropped_backpack = {}

-- Store spell inventory in dropped backpack
function dropped_backpack.create_at_death(player_data, x, y)
    -- Get all spells from inventory_full
    local spells = inventory_helper.get_inventory_items(player_data, "inventory_full")
    local spell_data = {}
    
    for _, spell in ipairs(spells) do
        table.insert(spell_data, inventory_helper.serialize_single_item(spell))
    end
    
    -- Spawn dropped backpack entity
    local bp_entity = EntityLoad("mods/quant.ew/data/entities/survival/dropped_backpack.xml", x, y)
    
    -- Store serialized spells in VariableStorageComponent
    local storage = EntityGetFirstComponentIncludingDisabled(bp_entity, "VariableStorageComponent")
    ComponentSetValue2(storage, "value_string", bitser.dumps(spell_data))
    
    -- Drop wands on ground nearby
    local wands = inventory_helper.get_inventory_items(player_data, "inventory_quick")
    for i, wand in ipairs(wands) do
        EntityRemoveFromParent(wand)
        local wx = x + (i - 2) * 15  -- Spread wands out
        EntitySetTransform(wand, wx, y - 10)
        EntitySetComponentsWithTagEnabled(wand, "enabled_in_world", true)
    end
    
    return bp_entity
end

-- Open dropped backpack UI (similar to inventory)
function dropped_backpack.open_ui(backpack_entity, player_entity)
    -- Get stored spell data
    local storage = EntityGetFirstComponentIncludingDisabled(backpack_entity, "VariableStorageComponent")
    local spell_data_str = ComponentGetValue2(storage, "value_string")
    local spells = bitser.loads(spell_data_str)
    
    -- Show custom GUI for spell retrieval
    -- This will need a custom GUI implementation
    ctx.survival_dropped_backpack_open = backpack_entity
    ctx.survival_dropped_backpack_spells = spells
end

return dropped_backpack
```

---

## Phase 5: Storage Chest System

### Concept

- Item that players can carry and place
- Creates a persistent chest when placed
- 6x6 grid inventory accessible via 'E' key
- Networked so all players see same contents

### Chest Entity

Similar to backpack but with:
- Larger sprite
- Permanent placement (doesn't despawn)
- Network sync for contents

### Chest UI

The chest needs a custom GUI. We can reuse concepts from the inventory system:

```lua
-- storage_chest.lua
local gui = GuiCreate()
local chest = {}

local GRID_SIZE = 6
local SLOT_SIZE = 20

function chest.render_ui(chest_entity)
    if ctx.survival_chest_open ~= chest_entity then return end
    
    GuiStartFrame(gui)
    local screen_w, screen_h = GuiGetScreenDimensions(gui)
    
    -- Background panel
    local panel_x = (screen_w - GRID_SIZE * SLOT_SIZE) / 2
    local panel_y = (screen_h - GRID_SIZE * SLOT_SIZE) / 2
    
    GuiImage(gui, 1, panel_x - 10, panel_y - 10, 
             "mods/quant.ew/files/system/survival/sprites/chest_bg.png", 1, 1, 1)
    
    -- Render slots
    local spells = get_chest_contents(chest_entity)
    for row = 0, GRID_SIZE - 1 do
        for col = 0, GRID_SIZE - 1 do
            local slot_idx = row * GRID_SIZE + col + 1
            local sx = panel_x + col * SLOT_SIZE
            local sy = panel_y + row * SLOT_SIZE
            
            -- Empty slot background
            GuiImage(gui, 100 + slot_idx, sx, sy, 
                     "mods/quant.ew/files/system/survival/sprites/slot.png", 1, 1, 1)
            
            -- Spell icon if present
            if spells[slot_idx] then
                -- Render spell sprite
                render_spell_icon(gui, 200 + slot_idx, sx, sy, spells[slot_idx])
            end
        end
    end
    
    -- Close button
    if GuiButton(gui, 999, panel_x + GRID_SIZE * SLOT_SIZE - 20, panel_y - 25, "X") then
        ctx.survival_chest_open = nil
    end
end
```

### Network Sync for Chests

```lua
-- RPC functions for chest sync
rpc.opts_reliable()
function rpc.chest_contents_changed(chest_id, slot, spell_data)
    -- Update local chest contents
    local chest_entity = get_chest_by_network_id(chest_id)
    if chest_entity then
        update_chest_slot(chest_entity, slot, spell_data)
    end
end

rpc.opts_reliable()
function rpc.request_chest_contents(chest_id)
    if ctx.is_host then
        -- Send full chest contents to requester
        local contents = get_full_chest_contents(chest_id)
        rpc.send_chest_contents(chest_id, contents)
    end
end
```

---

## Phase 6: Integration & Respawn System

### Modified Death Handler

In `survival.lua`, we need to hook into the death system:

```lua
-- survival.lua
local kammi = dofile_once("mods/quant.ew/files/system/survival/kammi_house.lua")
local dropped_backpack = dofile_once("mods/quant.ew/files/system/survival/dropped_backpack.lua")
local chest_sys = dofile_once("mods/quant.ew/files/system/survival/storage_chest.lua")

local module = {}

-- Track the house location for respawning
local house_spawn_point = nil

function module.on_local_player_spawn(my_player)
    -- Give host the Kammi item
    if ctx.is_host and not GameHasFlagRun("survival_house_placed") then
        kammi.give_to_player(my_player.entity)
    end
end

-- Override death behavior
function module.survival_death_handler(player_entity)
    local x, y = EntityGetTransform(player_entity)
    local player_data = ctx.my_player
    
    -- Create dropped backpack with spells
    dropped_backpack.create_at_death(player_data, x, y)
    
    -- Respawn at house
    if house_spawn_point then
        -- Teleport to house
        EntitySetTransform(player_entity, house_spawn_point.x, house_spawn_point.y)
        
        -- Restore health
        util.set_ent_health(player_entity, { 1.0, 1.0 })  -- 25 HP
        
        -- Clear inventory
        clear_inventory(player_data)
        
        -- Give default wand
        give_starter_wand(player_entity)
    end
end

-- Hook into world update for chest/dropped backpack interaction
function module.on_world_update()
    -- Check for E key press near chests/dropped backpacks
    if InputIsKeyJustDown(18) then  -- E key
        check_nearby_interactables()
    end
    
    -- Render chest UI if open
    if ctx.survival_chest_open then
        chest_sys.render_ui(ctx.survival_chest_open)
    end
    
    -- Render dropped backpack UI if open
    if ctx.survival_dropped_backpack_open then
        dropped_backpack.render_ui(ctx.survival_dropped_backpack_open)
    end
end

return module
```

---

## Phase 7: Build & Compilation Process

### Prerequisites (Windows)

1. **Rust toolchain**: Install from https://rustup.rs/
2. **Target for ewext**: `rustup target add i686-pc-windows-gnu`
3. **MinGW-w64**: For cross-compiling the 32-bit DLL
4. **Python 3**: For build scripts

### Build Steps

```powershell
# 1. Navigate to project directory
cd D:\Code\noita-survival\noita_entangled_worlds-master\noita_entangled_worlds-master

# 2. Build the ewext (Noita native extension)
cd ewext
cargo build --release --target=i686-pc-windows-gnu
copy target\i686-pc-windows-gnu\release\ewext.dll ..\quant.ew\ewext.dll
cd ..

# 3. Build the proxy launcher
cd noita-proxy
cargo build --release
cd ..

# The built proxy will be at:
# noita-proxy/target/release/noita_proxy.exe
```

### Deploying Changes

1. **Lua mod changes**: Copy `quant.ew/` folder to Noita mods directory
2. **Proxy changes**: Replace the executable in `C:\Users\Darren\Documents\Noita-Multiplayer\`

### Distribution

To create a release archive:
```powershell
python scripts/make_release_assets.py
```

This creates:
- `noita-proxy-win.zip` - Windows proxy + mod
- `noita-proxy-linux.zip` - Linux version
- `noita-proxy-macos.zip` - macOS version

---

## Implementation Order

### Week 1: Foundation
1. ✅ Understand codebase
2. Add `survival_mode` option to proxy launcher
3. Create basic survival system module skeleton
4. Pass survival mode setting to Lua mod

### Week 2: Kammi House
1. Create house entity with indestructible structure
2. Implement door mechanism
3. Give Kammi to host on spawn
4. Set respawn point when house is placed

### Week 3: Death System
1. Create dropped backpack entity
2. Implement death handler that:
   - Drops wands
   - Creates dropped backpack with spells
   - Teleports to house
3. Network sync for death/respawn

### Week 4: Storage & UI
1. Create storage chest entity
2. Implement chest placement
3. Create chest UI (6x6 grid)
4. Implement drag-and-drop spell management
5. Network sync for chest contents

### Week 5: Polish & Testing
1. Testing with multiple players
2. Bug fixes
3. UI polish
4. Documentation

---

## Technical Notes

### Noita Lua API Key Functions

```lua
-- Entity management
EntityLoad(filename, x, y)
EntityKill(entity_id)
EntitySetTransform(entity_id, x, y)
EntityGetTransform(entity_id)
EntityAddChild(parent, child)
EntityRemoveFromParent(entity_id)

-- Components
EntityGetFirstComponentIncludingDisabled(entity_id, component_type)
ComponentSetValue2(component_id, key, value)
ComponentGetValue2(component_id, key)

-- Inventory
GameGetAllInventoryItems(entity_id)

-- GUI
GuiCreate()
GuiStartFrame(gui)
GuiImage(gui, id, x, y, sprite, alpha, scale, rotation)
GuiButton(gui, id, x, y, text)
GuiGetScreenDimensions(gui)

-- Input
InputIsKeyJustDown(key_code)
InputIsMouseButtonDown(button)

-- Networking (mod-specific)
net.new_rpc_namespace()
rpc.opts_reliable()
rpc.opts_everywhere()
```

### Key Codes Reference
- `18` = E (interact)
- `42` = Left Shift
- `1` = Escape

### Material IDs for Indestructible Structures
- `steel_static` - Cannot be destroyed by most means
- `rock_static` - Similar to steel
- Custom materials can be added in `materials.xml`

---

## Files to Create

```
quant.ew/
├── data/entities/survival/
│   ├── kammi_survival.xml
│   ├── dropped_backpack.xml
│   └── storage_chest.xml
├── files/system/survival/
│   ├── survival.lua
│   ├── kammi_house.lua
│   ├── dropped_backpack.lua
│   ├── storage_chest.lua
│   └── sprites/
│       ├── dropped_backpack.png
│       ├── chest.png
│       ├── slot.png
│       └── house/
│           ├── wall.png
│           └── door_open.png
│           └── door_closed.png
└── translations.csv (add survival mode strings)

noita-proxy/
├── src/lib.rs (modify)
├── src/net.rs (modify)
└── assets/lang/en-US/main.ftl (modify)
```

---

## Testing Checklist

- [ ] Survival mode toggle appears in proxy settings
- [ ] Setting is correctly passed to Lua mod
- [ ] Host receives Kammi item on spawn
- [ ] House can be placed and is indestructible
- [ ] Door opens and closes
- [ ] Death creates dropped backpack with spells
- [ ] Wands drop on the ground
- [ ] Player respawns at house
- [ ] Dropped backpack UI shows spell contents
- [ ] Spells can be retrieved from dropped backpack
- [ ] Storage chest can be placed
- [ ] Chest UI works correctly
- [ ] Multiple players can access same chest
- [ ] All features sync correctly in multiplayer
- [ ] No crashes or memory leaks

---

## Build Process & Compilation

### Prerequisites

1. **Rust Toolchain**
   ```bash
   # Install Rust via rustup
   curl --proto '=https' --tlsv1.2 -sSf https://sh.rustup.rs | sh
   
   # Add Windows cross-compilation targets
   rustup target add x86_64-pc-windows-gnu    # For Windows builds
   rustup target add i686-pc-windows-gnu      # For 32-bit ewext builds
   ```

2. **Cross-compilation tools** (for Linux builds targeting Windows)
   ```bash
   # On Ubuntu/Debian
   sudo apt install mingw-w64
   
   # Or install cross (simpler)
   cargo install cross
   ```

3. **Python 3** (for release scripts)
   ```bash
   pip install tomllib  # Usually included in Python 3.11+
   ```

4. **Steam Redistributables**
   - `steam_api64.dll` (Windows)
   - `libsteam_api.so` (Linux)
   - These are in `redist/` directory

### Building the Proxy Launcher

**Development Build (Debug):**
```bash
cd noita_entangled_worlds-master/noita_entangled_worlds-master

# Build the proxy
cd noita-proxy
cargo build

# The binary will be in:
# target/debug/noita-proxy.exe (Windows)
# target/debug/noita-proxy (Linux)
```

**Release Build:**
```bash
cd noita-proxy

# Windows target (from Linux with cross-compilation)
cargo build --release --target x86_64-pc-windows-gnu

# Linux target
cargo build --release

# Or use the release-lto profile for smaller binary
cross build --profile release-lto --target x86_64-unknown-linux-gnu
```

### Building the ewext (Noita Extension DLL)

The ewext is a 32-bit Windows DLL that hooks into Noita:

```bash
cd ewext

# Build for 32-bit Windows
cargo build --release --target=i686-pc-windows-gnu

# Copy to mod folder
cp target/i686-pc-windows-gnu/release/ewext.dll ../quant.ew/ewext.dll
```

### Using the Justfile

The project includes a `Justfile` for common tasks (requires [just](https://github.com/casey/just)):

```bash
# Install just
cargo install just

# Then use commands like:
just build              # Build proxy (debug + release)
just build_ext          # Build ewext DLL
just build_ext_debug    # Build ewext DLL (debug)
just run                # Run proxy in debug mode
just run-rel            # Run proxy in release mode
just release            # Check everything before release
just make_release_assets  # Build release packages
```

### Creating Release Packages

For distributing the mod:

```bash
# Run the release asset script
python scripts/make_release_assets.py

# This creates:
# - target/noita-proxy-win.zip   (Windows proxy + steam_api64.dll)
# - target/noita-proxy-linux.zip (Linux proxy + libsteam_api.so)
# - target/quant.ew.zip          (Lua mod files)
```

### Testing Your Changes

1. **Lua Mod Only** (no recompilation needed):
   - Edit files in `quant.ew/files/system/survival/`
   - Changes take effect on next Noita game start
   
2. **Proxy Changes** (needs recompilation):
   - Edit files in `noita-proxy/src/`
   - Run `cargo build` to compile
   - Restart the proxy application

3. **Full Test Cycle**:
   ```bash
   # 1. Build everything
   just build_ext
   cd noita-proxy && cargo build --release
   
   # 2. Copy ewext to mod folder
   cp ewext/target/i686-pc-windows-gnu/release/ewext.dll quant.ew/ewext.dll
   
   # 3. Run proxy (it will use the quant.ew folder)
   cd noita-proxy && cargo run --release
   ```

### Troubleshooting Build Issues

| Issue | Solution |
|-------|----------|
| Missing `mingw-w64` | Install: `sudo apt install mingw-w64` |
| Rust target not found | Add target: `rustup target add <target>` |
| Steam library errors | Ensure `steam_api64.dll`/`libsteam_api.so` in correct location |
| Cargo build slow | Use `cargo build --release` for faster runtime, slower compile |
| ewext DLL not loading | Ensure 32-bit target: `i686-pc-windows-gnu` |

---

## Development Tools Setup

### Lua Type Definitions (AutoLuaAPI)

For IDE autocomplete and type checking, download the Noita Lua API definitions:

**Repository**: [NathanSnail/AutoLuaAPI](https://github.com/NathanSnail/AutoLuaAPI)

**Setup for VS Code with Lua Language Server**:
1. Install the "Lua" extension by sumneko
2. Download `out.lua` from the repository
3. Add to your workspace's `.vscode/settings.json`:
```json
{
    "Lua.workspace.library": [
        "path/to/out.lua"
    ]
}
```

**Key API Functions for Survival Mode**:
```lua
-- Entity Management
EntityLoad(filename, x, y)                    -- Spawn backpack/chest entities
EntityKill(entity_id)                         -- Clean up entities
EntitySetTransform(entity_id, x, y, rotation) -- Teleport player to house
EntityAddChild(parent, child)                 -- Add items to inventory
EntityRemoveFromParent(entity_id)             -- Drop items from inventory

-- Component Access  
EntityGetFirstComponentIncludingDisabled(entity_id, "DamageModelComponent")
ComponentSetValue2(component_id, "hp", value)
ComponentGetValue2(component_id, "hp")

-- Inventory
GameGetAllInventoryItems(entity_id)           -- Get player's items

-- Script Callbacks (LuaComponent)
-- script_death(damage_type, message, responsible_entity, drop_items)
-- script_interacting(who_interacted, entity_interacted, interactable_name)
-- script_item_pickup(item, pickupper, item_name)
```

### XML Schema Definitions (noita_xml_xsd)

For validating and autocompleting entity XML files:

**Repository**: [NathanSnail/noita_xml_xsd](https://github.com/NathanSnail/noita_xml_xsd)

**Setup for VS Code**:
1. Install the "XML" extension by Red Hat
2. Clone or download the XSD files
3. Reference in your XML files:
```xml
<?xml version="1.0" encoding="UTF-8"?>
<Entity xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance"
        xsi:noNamespaceSchemaLocation="path/to/entity.xsd">
    <!-- Your entity definition -->
</Entity>
```

**Key Components for Survival Mode**:
- `DamageModelComponent` - For making structures indestructible
- `ItemComponent` - For backpack/chest pickup behavior
- `InteractableComponent` - For E-key interactions with chests
- `VariableStorageComponent` - For storing spell data
- `PhysicsBodyComponent` - For item physics
- `LuaComponent` - For custom scripting

---

## Noita Wiki Modding Reference

The [Noita Modding: Basics](https://noita.wiki.gg/wiki/Modding:_Basics) page is the central hub for all modding documentation. Key sections relevant to our survival mode:

### Wiki Navigation Structure

```
Modding (Main Page)
├── Modding: Basics          ← Start here for fundamentals
│   ├── Directory Structure
│   ├── init.lua & mod.xml
│   ├── File Referencing
│   └── Mod Restrictions
├── Modding: Lua API         ← Function reference
│   ├── Entity Functions
│   ├── Component Functions
│   ├── World Functions
│   └── GUI Functions
├── Modding: Components      ← XML component attributes
│   ├── DamageModelComponent
│   ├── ItemComponent
│   ├── InteractableComponent
│   └── LuaComponent
├── Modding: Materials       ← Custom materials
├── Modding: Pixel Scenes    ← For building structures
├── Modding: Using CMake     ← Build automation
└── Modding: Audio           ← Custom sounds
```

### Key Concepts from Modding: Basics

**1. Mod Directory Structure**
```
myMod/
├── data/           # Mirrors game data - for replacements
├── files/          # Custom assets and scripts
├── init.lua        # Entry point with game hooks
└── mod.xml         # Mod metadata
```

**2. File Referencing Rules**
```lua
-- Files in data/ use partial paths
dofile_once("data/scripts/lib/utilities.lua")

-- Files in files/ require full mod path
dofile_once("mods/quant.ew/files/system/survival/survival.lua")
```

**3. Lua Hooks (in init.lua)**
```lua
function OnModPreInit()     -- Before mod loads
function OnModInit()        -- During mod load
function OnModPostInit()    -- After mod loads
function OnWorldInitialized() -- World created
function OnPlayerSpawned(player_entity) -- Player spawned
function OnPlayerDied(player_entity)    -- Player died
function OnWorldPreUpdate() -- Before each frame
function OnWorldPostUpdate() -- After each frame
```

**4. Entity-Component-System (ECS)**
- Entities are containers (just IDs)
- Components define behavior and data
- Tags categorize entities for queries
- Use `EntityGetWithTag()` for efficient queries

### Relevant Wiki Pages for Survival Mode

| Feature | Wiki Page | What We Learn |
|---------|-----------|---------------|
| House Structure | Modding: Pixel Scenes | How to create buildings using PNG images |
| Indestructible Materials | Modding: Materials | Creating custom damage-immune materials |
| Backpack/Chest | Modding: Components | ItemComponent, InteractableComponent setup |
| Death System | Modding: Lua API | EntityLoad, EntityKill, inventory functions |
| Custom UI | Modding: Lua API | Gui* functions for chest interface |
| Spawning Items | Modding: Lua API | EntityLoad, EntityAddChild for inventory |

### Pixel Scenes (for Kammi House)

Pixel scenes let us create structures from PNG images where colors map to materials:

```lua
-- Load a pixel scene (PNG-based structure)
LoadPixelScene(
    "mods/quant.ew/files/system/survival/scenes/house.png",  -- visual
    "mods/quant.ew/files/system/survival/scenes/house_materials.png", -- materials
    x, y,
    "", -- background image (optional)
    true, -- skip biome checks
    true  -- skip edge textures
)
```

**Color to Material Mapping:**
- Create a `_materials.png` where each pixel color maps to a material
- Use indestructible materials like `steel_static` for walls
- Leave gaps (transparent) for doors

### Custom Materials (for indestructible house)

We can create a custom indestructible material in `materials.xml`:

```xml
<Material
    name="survival_house_wall"
    ui_name="House Wall"
    tags="[solid]"
    density="2000"
    durability="999999"
    hp="999999"
    cell_type="solid"
    wang_color="FF808080"
    gfx_glow="0"
    liquid_static="1"
/>
```

---

## noitadata Reference (Local Copy)

We have a local copy of the [noitadata repository](https://github.com/NathanSnail/noitadata) in `noitadata-main/` (gitignored - for reference only).

This contains **extracted Noita game data files** including all sprites, entity definitions, materials, and scripts.

### Directory Structure

```
noitadata-main/noitadata-main/data/
├── buildings_gfx/          # Building sprites (stash.png, chest_*.png, etc.)
├── entities/               # All entity XML definitions
│   ├── buildings/          # Buildings, teleports, traps
│   ├── items/              # Items, pickups, chests
│   └── props/              # Props, pixel scene structures
├── items_gfx/              # Item sprites
├── materials.xml           # Full material definitions (17,000+ lines!)
├── biome_impl/             # Pixel scene PNGs for structures
└── scripts/                # Lua scripts
```

### Key Resources for Survival Mode

| Resource | Location | Usage |
|----------|----------|-------|
| **Stash sprite** | `data/buildings_gfx/stash.png` | Dropped backpack visual |
| **Stash animation** | `data/buildings_gfx/stash.xml` | Has open/close animations! |
| **Chest sprites** | `data/buildings_gfx/chest_*.png` | Storage chest visuals |
| **Chest entity** | `data/entities/items/pickup/chest_random.xml` | Reference for chest implementation |
| **Teleport entity** | `data/entities/buildings/teleport.xml` | TeleportComponent usage |
| **Safe haven** | `data/entities/buildings/safe_haven_building.xml` | PixelSceneComponent example |
| **Materials** | `data/materials.xml` | All material properties |

### Stash Animation Data

The `stash.xml` sprite has useful animations we could use for the dropped backpack:

```xml
<!-- From data/buildings_gfx/stash.xml -->
<Sprite filename="data/buildings_gfx/stash.png" offset_x="10" offset_y="19">
    <RectAnimation name="stand" />      <!-- Closed state -->
    <RectAnimation name="opening" />    <!-- Open animation -->
    <RectAnimation name="open" />       <!-- Open state -->
    <RectAnimation name="closing" />    <!-- Close animation -->
    <RectAnimation name="shake" />      <!-- Shake when interacted -->
</Sprite>
```

### TeleportComponent Example

For the Kammi house entry/exit system, we could use TeleportComponent:

```xml
<!-- From data/entities/buildings/teleport.xml -->
<TeleportComponent
    target_x_is_absolute_position="1"
    target.x="-677" 
    target.y="280" 
/>
<HitboxComponent 
    aabb_min_x="-15" aabb_min_y="-15"
    aabb_max_x="15" aabb_max_y="15" 
/>
```

### PixelSceneComponent Example

For spawning complete structures (alternative to using game's Kammi):

```xml
<!-- From data/entities/buildings/safe_haven_building.xml -->
<PixelSceneComponent
    pixel_scene="data/biome_impl/safe_haven.png"
    pixel_scene_visual="data/biome_impl/safe_haven_visual.png"
    pixel_scene_background="data/biome_impl/safe_haven_background.png"
    offset_x="-80"
    offset_y="-60"
    skip_biome_checks="1"
/>
```

### Materials Reference

The `materials.xml` file contains all game materials. Key properties for indestructible structures:

- `durability` - Higher = harder to destroy
- `hp` - Hit points before breaking
- `cell_type` - solid, liquid, gas, fire
- `liquid_static` - Prevents material from flowing
- Tags like `[solid]`, `[static]`, `[indestructible]`

**Potentially useful existing materials:**
- `steel_static` - Strong static metal
- `rock_static` - Indestructible rock
- `templebrick_static` - Temple walls

### Outstanding Issues & Solutions

| Issue | noitadata Solution |
|-------|-------------------|
| Dropped backpack needs animations | Use `stash.xml` animation definitions for open/close states |
| Need teleport mechanics | Reference `teleport.xml` for TeleportComponent setup |
| Custom house structure | Use PixelSceneComponent like `safe_haven_building.xml` |
| Find indestructible materials | Search `materials.xml` for high durability/hp values |
| Reference existing chests | Use `chest_random.xml` entity as template |

---

## Build & Deployment Notes

### Critical Learnings

1. **Don't replace the entire mod folder** - The official mod includes `ewext.dll` (native extension) which we don't build. Always merge changes into the working baseline.

2. **Version must match GitHub releases** - The proxy checks GitHub for the version tag. Use an existing version like `1.6.2` in `Cargo.toml`.

3. **Use short paths on Windows** - Build fails with long paths. Use `D:\ew` instead of deep nested paths.

4. **ewext.dll location** - Must be in `quant.ew/` root folder (not in NoitaPatcher/).

5. **Backup first** - Keep `quant.ew.zip` as your baseline. Extract when needed.

### Deployment Checklist

```powershell
# 1. Start with working baseline (from backup)
Expand-Archive -Path "F:\...\mods\quant.ew.zip" -DestinationPath "F:\...\mods\" -Force

# 2. Copy ONLY survival system files
xcopy /E /I /Y "source\quant.ew\files\system\survival" "F:\...\mods\quant.ew\files\system\survival"

# 3. Update init.lua (add survival loading block)

# 4. Copy custom proxy (if Rust changes made)
Copy-Item "D:\ew\noita-proxy\target\release\noita-proxy.exe" "C:\Users\...\Noita-Multiplayer\noita_proxy.exe"

# 5. Verify version.lua exists and matches proxy
Get-Content "F:\...\mods\quant.ew\files\version.lua"  # Should return "1.6.2"
```

### File Locations

| Component | Path |
|-----------|------|
| Source Code | `D:\Code\noita-survival\noita_entangled_worlds-survival\` |
| Build Dir (short path) | `D:\ew\` |
| Proxy Exe | `C:\Users\<user>\Documents\Noita-Multiplayer\noita_proxy.exe` |
| Installed Mod | `<Steam>\steamapps\common\Noita\mods\quant.ew\` |
| Mod Backup | `<Steam>\steamapps\common\Noita\mods\quant.ew.zip` |
| Noita Log | Proxy UI → "Noita Log" tab |

---

## References

- [Noita Wiki - Modding](https://noita.wiki.gg/wiki/Modding)
- [Noita Wiki - Modding: Basics](https://noita.wiki.gg/wiki/Modding:_Basics) ⭐ Start here
- [Noita Wiki - Kammi](https://noita.wiki.gg/wiki/Kammi)
- [Entangled Worlds GitHub](https://github.com/IntQuant/noita_entangled_worlds)
- [Noita API Documentation](https://github.com/IntQuant/noita_entangled_worlds/tree/master/docs)
- [AutoLuaAPI - Lua Type Definitions](https://github.com/NathanSnail/AutoLuaAPI)
- [noita_xml_xsd - XML Schemas](https://github.com/NathanSnail/noita_xml_xsd)
- [noitadata - Game Data Files](https://github.com/NathanSnail/noitadata) ⭐ Local copy in `noitadata-main/`

