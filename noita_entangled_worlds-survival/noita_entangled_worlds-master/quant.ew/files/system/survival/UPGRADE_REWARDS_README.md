# Upgrade Rewards System

## Reference
**Spell and Perk IDs**: https://noita.fandom.com/wiki/Modding:Spell_and_Perk_IDs

Use this wiki page to find the correct action IDs for spells and perk IDs.

## Overview

The Upgrade Rewards System provides a "Select One" mechanic for Holy Mountain upgrades. Instead of directly purchasing upgrades, players choose from 3 reward options (spells or perks) when they click an unlocked upgrade slot.

## Architecture

### Files

- **`upgrade_rewards.lua`** - Main module handling:
  - Reward definitions for each tier
  - Selection UI rendering
  - Reward delivery (spells/perks)
  - Player choice persistence
  - Rebuy functionality

- **`base_upgrades.lua`** - Defines upgrade slots (1x6 grid):
  - Each slot corresponds to a Holy Mountain tier (1-6)
  - Shows initial icon before player chooses
  - After choice, icon updates to chosen item

- **`base_storage.lua`** - Integrates with reward system:
  - Clicking unlocked upgrade opens selection UI (or rebuys if already chosen)
  - Tooltip shows chosen item info and rebuy cost

## Flow

### First Time Selection
1. Player reaches Holy Mountain → Tier X upgrade unlocks
2. Player opens base inventory
3. Player clicks unlocked upgrade slot
4. Base storage UI closes
5. "Select One: [Title]" UI opens with 3 options
6. Player hovers to see tooltips (name, description, type)
7. Player clicks one option
8. Reward is delivered:
   - **Spell**: Added to spell inventory, or dropped if full
   - **Perk**: Applied immediately via `perk_spawn` + `perk_pickup`
9. Choice is saved to Globals for persistence
10. Selection UI closes

### Rebuy (After First Choice)
1. Player opens base inventory
2. Upgrade slot now shows the chosen item's icon
3. Tooltip shows: item name, description, "Rebuy: 100g"
4. Player clicks → pays 100g → gets another copy

## Reward Definitions

Defined in `upgrade_rewards.lua` → `TIER_REWARDS`:

```lua
local TIER_REWARDS = {
    [1] = {  -- First Holy Mountain
        title = "Digging Tool",
        options = {
            { type = "spell", id = "DIGGER", name = "Digging Bolt" },
            { type = "spell", id = "SLOW_BULLET", name = "Energy Orb" },
            { type = "spell", id = "BUCKSHOT", name = "Triplicate Bolt" },
        }
    },
    [2] = { ... },  -- Customize as needed
    -- ... tiers 3-6
}
```

### Option Structure
```lua
{
    type = "spell",       -- "spell" or "perk"
    id = "DIGGER",        -- Action ID (spell) or Perk ID (perk)
    name = "Digging Bolt" -- Display name for UI
}
```

## Spell Delivery

```lua
-- Creates spell entity at player position
local spell_entity = CreateItemActionEntity(action_id, x, y)

-- If inventory has space:
--   Add to inventory_full (spell inventory)
-- Else:
--   Drop on ground near player
```

## Perk Delivery

```lua
-- Load perk functions
dofile_once("data/scripts/perks/perk_list.lua")

-- Spawn perk entity and immediately pick it up
local perk_entity = perk_spawn(x, y - 8, perk_id)
perk_pickup(perk_entity, player_entity, nil, true, false)
```

## Persistence

Choices are saved to Noita Globals:

```lua
-- Key: "survival_upgrade_choices"
-- Format: "tier:type:id;tier:type:id;..."
-- Example: "1:spell:DIGGER;3:perk:EXTRA_HP"

GlobalsSetValue("survival_upgrade_choices", serialized)
GlobalsGetValue("survival_upgrade_choices", "")
```

## Customization

### Adding New Tiers
1. Add entry to `TIER_REWARDS` in `upgrade_rewards.lua`
2. Add corresponding upgrade in `base_upgrades.lua`
3. Ensure tier numbers match

### Changing Rewards
Edit `TIER_REWARDS` in `upgrade_rewards.lua`:
- Change `title` for the selection UI header
- Modify `options` array with desired spells/perks
- Use valid Noita Action IDs for spells
- Use valid Noita Perk IDs for perks

### Spell Action IDs
Common examples (from [Noita Wiki](https://noita.fandom.com/wiki/Modding:Spell_and_Perk_IDs)):
- `DIGGER` - Digging Bolt
- `BOUNCY_ORB` - Energy Orb
- `BUCKSHOT` - Triplicate Bolt
- `BOMB` - Bomb
- `LIGHTNING` - Lightning Bolt
- `BLACK_HOLE` - Black Hole
- `CHAINSAW` - Chainsaw
- `LASER` - Concentrated Light

### Perk IDs
Common examples:
- `EXTRA_HP` - Extra HP
- `PROTECTION_FIRE` - Fire Immunity
- `PROTECTION_ELECTRICITY` - Electric Immunity
- `VAMPIRISM` - Vampirism

## UI Layout

```
┌─────────────────────────────────────┐
│         Select One: [Title]         │
│                                     │
│    ┌────┐   ┌────┐   ┌────┐        │
│    │ 🔮 │   │ ⚡ │   │ 💥 │        │
│    └────┘   └────┘   └────┘        │
│                                     │
│      Click to choose (permanent)    │
└─────────────────────────────────────┘

Tooltip (on hover):
┌─────────────────┐
│ DIGGING BOLT    │
│                 │
│ A bolt that     │
│ digs through    │
│ terrain.        │
│                 │
│ [Spell]         │
└─────────────────┘
```

## Constants

```lua
-- In upgrade_rewards.lua
local REBUY_COST = 100  -- Gold cost to rebuy chosen item
```

## Integration Points

### survival.lua
```lua
-- Load module
upgrade_rewards = dofile_once("mods/quant.ew/files/system/survival/upgrade_rewards.lua")

-- Wire to base_storage
base_storage.set_upgrade_rewards(upgrade_rewards)

-- Initialize (load persistence)
upgrade_rewards.initialize()

-- Render in world update
upgrade_rewards.render()
```

### base_storage.lua
```lua
-- On upgrade click:
if has_chosen then
    upgrade_rewards.rebuy(tier)
else
    base_storage.close()
    upgrade_rewards.open_selection(tier)
end
```

## Future Considerations

- Tier 7 upgrade could auto-trigger when any player reaches the 7th Holy Mountain
- Could add networked syncing so all players see each other's choices
- Could add visual effects when selecting/receiving rewards

