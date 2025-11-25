# Development Environment Setup

This guide explains how to set up your development environment for modifying the Noita Entangled Worlds mod with survival features.

## Prerequisites

### 1. Rust Toolchain (for Proxy Launcher)

Install Rust from https://rustup.rs/

After installation, add the 32-bit Windows target for the native extension:
```powershell
rustup target add i686-pc-windows-gnu
```

You'll also need MinGW-w64 for cross-compilation:
- Download from: https://www.mingw-w64.org/downloads/
- Or use MSYS2: `pacman -S mingw-w64-i686-gcc`

### 2. Python 3 (for build scripts)

Install Python 3.9+ from https://python.org

### 3. VS Code Extensions (Recommended)

Install these extensions for the best development experience:

- **Lua** by sumneko - Lua language server with autocomplete
- **XML** by Red Hat - XML validation and autocomplete
- **rust-analyzer** - Rust language support
- **Even Better TOML** - Cargo.toml support

---

## Lua Development Setup

### AutoLuaAPI - Type Definitions

The [AutoLuaAPI](https://github.com/NathanSnail/AutoLuaAPI) project provides complete type annotations for Noita's Lua API. This gives you:

- ✅ Function autocomplete
- ✅ Parameter hints
- ✅ Return type information
- ✅ Error detection for wrong types

**Setup Steps:**

1. Download `out.lua` from https://github.com/NathanSnail/AutoLuaAPI/blob/master/out.lua

2. Create `.vscode/settings.json` in the project root:
```json
{
    "Lua.workspace.library": [
        "${workspaceFolder}/tools/noita_api"
    ],
    "Lua.diagnostics.globals": [
        "np",
        "ewext",
        "ctx",
        "util",
        "net",
        "constants",
        "inventory_helper",
        "player_fns",
        "async",
        "wait"
    ],
    "Lua.runtime.version": "LuaJIT",
    "Lua.workspace.checkThirdParty": false
}
```

3. Place `out.lua` in `tools/noita_api/out.lua`

### Key API Functions Reference

```lua
-- ============ ENTITY FUNCTIONS ============

-- Spawn an entity at position
---@param filename string
---@param x number?
---@param y number?
---@return entity_id
EntityLoad(filename, x, y)

-- Kill/remove an entity
---@param entity_id entity_id
EntityKill(entity_id)

-- Check if entity exists
---@param entity_id entity_id
---@return boolean
EntityGetIsAlive(entity_id)

-- Get/Set entity position
---@param entity_id entity_id
---@return number x, number y, number rotation, number scale_x, number scale_y
EntityGetTransform(entity_id)

---@param entity_id entity_id
---@param x number
---@param y number
---@param rotation number?
---@param scale_x number?
---@param scale_y number?
EntitySetTransform(entity_id, x, y, rotation, scale_x, scale_y)

-- Parent/child relationships
EntityAddChild(parent_id, child_id)
EntityRemoveFromParent(entity_id)
EntityGetParent(entity_id)
EntityGetAllChildren(entity_id) -- returns table or nil

-- Tags
EntityAddTag(entity_id, tag)
EntityRemoveTag(entity_id, tag)
EntityHasTag(entity_id, tag)
EntityGetWithTag(tag) -- returns table of entity_ids
EntityGetInRadiusWithTag(x, y, radius, tag)

-- ============ COMPONENT FUNCTIONS ============

-- Get first component of type
---@param entity_id entity_id
---@param component_type string
---@param tag string?
---@return component_id
EntityGetFirstComponentIncludingDisabled(entity_id, component_type, tag)

-- Get/Set component values
ComponentGetValue2(component_id, key)
ComponentSetValue2(component_id, key, value)

-- Add component
EntityAddComponent2(entity_id, component_type, {
    key1 = value1,
    key2 = value2,
})

-- ============ INVENTORY FUNCTIONS ============

-- Get all items in player's inventory
---@param entity_id entity_id
---@return entity_id[]?
GameGetAllInventoryItems(entity_id)

-- ============ GUI FUNCTIONS ============

GuiCreate()
GuiDestroy(gui)
GuiStartFrame(gui)
GuiText(gui, x, y, text)
GuiImage(gui, id, x, y, sprite_filename, alpha, scale, rotation)
GuiButton(gui, id, x, y, text)
GuiGetScreenDimensions(gui)
GuiGetPreviousWidgetInfo(gui)

-- ============ INPUT FUNCTIONS ============

InputIsKeyDown(key_code)
InputIsKeyJustDown(key_code)
InputIsMouseButtonDown(button)
InputGetMousePosOnScreen()

-- ============ GAME STATE ============

GameGetFrameNum()
GamePrint(message)
GameAddFlagRun(flag_name)
GameHasFlagRun(flag_name)
GameRemoveFlagRun(flag_name)

-- Globals (persistent within run)
GlobalsSetValue(key, value)
GlobalsGetValue(key, default_value)
```

### Common Key Codes

```lua
-- Letters
KEY_A = 4, KEY_B = 5, KEY_C = 6, KEY_D = 7, KEY_E = 8, KEY_F = 9
-- etc.

-- Common keys
KEY_ESCAPE = 41
KEY_RETURN = 40
KEY_SPACE = 44
KEY_LSHIFT = 225
KEY_LCTRL = 224
KEY_TAB = 43

-- Mouse
MOUSE_LEFT = 1
MOUSE_RIGHT = 2
MOUSE_MIDDLE = 3
```

---

## XML Development Setup

### noita_xml_xsd - Schema Definitions

The [noita_xml_xsd](https://github.com/NathanSnail/noita_xml_xsd) project provides XSD schemas for Noita's XML files.

**Benefits:**
- ✅ XML autocomplete for components
- ✅ Validation of attribute names and types
- ✅ Documentation for all component properties

**Setup Steps:**

1. Clone or download: https://github.com/NathanSnail/noita_xml_xsd

2. Configure VS Code XML extension to use the schemas

3. Reference in your XML files:
```xml
<Entity tags="example_tag">
    <!-- Components go here -->
</Entity>
```

### Key Components for Survival Mode

**ItemComponent** - Makes entity pickupable
```xml
<ItemComponent
    item_name="$item_name"
    play_pick_sound="1"
    auto_pickup="0"
    is_stackable="0"
    custom_pickup_string="$pickup_hint"
/>
```

**InteractableComponent** - E-key interaction
```xml
<InteractableComponent
    name="my_interactable"
    ui_text="$interaction_hint"
    radius="20"
/>
```

**VariableStorageComponent** - Store arbitrary data
```xml
<VariableStorageComponent
    name="my_data"
    value_string=""
    value_int="0"
    value_bool="false"
    value_float="0.0"
/>
```

**DamageModelComponent** - Health and damage
```xml
<DamageModelComponent
    hp="100"
    max_hp="100"
    air_in_lungs="100"
    materials_that_damage=""
    materials_how_much_damage="0"
/>
```

**PhysicsBodyComponent** - Physics behavior
```xml
<PhysicsBodyComponent
    _tags="enabled_in_world"
    allow_sleep="1"
    is_kinematic="0"
    auto_clean="0"
/>
```

**LuaComponent** - Script hooks
```xml
<LuaComponent
    script_source_file="mods/mymod/script.lua"
    script_death="mods/mymod/on_death.lua"
    script_damage_received="mods/mymod/on_damage.lua"
    script_item_picked_up="mods/mymod/on_pickup.lua"
    script_interacting="mods/mymod/on_interact.lua"
/>
```

---

## Building the Project

### Prerequisites for Building

#### 1. Rust Toolchain
Install Rust from https://rustup.rs/

```powershell
# After installation, OPEN A NEW TERMINAL to refresh PATH
# Verify installation:
rustc --version
cargo --version

# Add 32-bit target for ewext.dll (required!)
rustup target add i686-pc-windows-msvc
```

#### 2. CMake
Required for building audio dependencies (audiopus_sys).

```powershell
winget install Kitware.CMake
# OPEN A NEW TERMINAL to refresh PATH
cmake --version
```

#### 3. Short Working Path (IMPORTANT!)
Windows has path length limits that break the build. **Clone/copy the project to a short path:**

```powershell
# BAD: D:\Code\noita-survival\noita_entangled_worlds-survival\noita_entangled_worlds-master\noita-proxy
# GOOD: D:\ew\noita-proxy

# Copy EVERYTHING to short path (ewext, shared, noita_api, noita-proxy):
xcopy /E /I "D:\Code\noita-survival\noita_entangled_worlds-survival\noita_entangled_worlds-master\ewext" "D:\ew\ewext"
xcopy /E /I "D:\Code\noita-survival\noita_entangled_worlds-survival\noita_entangled_worlds-master\shared" "D:\ew\shared"
xcopy /E /I "D:\Code\noita-survival\noita_entangled_worlds-survival\noita_entangled_worlds-master\noita_api" "D:\ew\noita_api"
xcopy /E /I "D:\Code\noita-survival\noita_entangled_worlds-survival\noita_entangled_worlds-master\noita-proxy" "D:\ew\noita-proxy"
```

### Critical: ewext.dll and noita-proxy.exe MUST Match!

The mod has two Rust components that **MUST be built from the same source code**:

| Component | Target | Purpose |
|-----------|--------|---------|
| `ewext.dll` | 32-bit (`i686-pc-windows-msvc`) | Runs inside Noita (injected via NoitaPatcher) |
| `noita-proxy.exe` | 64-bit (`x86_64-pc-windows-msvc`) | Launcher/lobby application |

Both depend on the `shared/` crate which defines the message serialization format. **If they're built from different commits, you'll get "Failed to decode message body" errors and the connection will drop.**

```
ewext/ ─────┐
            ├──► shared/  (message format)
noita-proxy/ ┘
```

### IMPORTANT: Use Tagged Release Source, Not Master Branch!

The master branch may have different code than the released versions. **Always download source from a release tag:**

```powershell
# Download v1.6.2 source (or whatever version matches your needs)
$version = "1.6.2"
Invoke-WebRequest -Uri "https://github.com/IntQuant/noita_entangled_worlds/archive/refs/tags/v$version.zip" -OutFile "D:\ew_v$version.zip"
Expand-Archive -Path "D:\ew_v$version.zip" -DestinationPath "D:\" -Force
# Source will be at: D:\noita_entangled_worlds-1.6.2\
```

### steam_api64.dll Must Also Match

The proxy requires a specific version of `steam_api64.dll`. Always copy it from the same source:

```powershell
Copy-Item "D:\noita_entangled_worlds-1.6.2\redist\steam_api64.dll" "C:\Users\$env:USERNAME\Documents\Noita-Multiplayer\" -Force
```

---

### Quick Build (Lua changes only)

**IMPORTANT:** Don't replace the entire mod folder! The official mod includes `ewext.dll` which we don't build. Instead, **merge your changes into the working baseline**.

#### First Time Setup - Create Working Baseline

```powershell
# 1. Keep the official mod as your baseline (from quant.ew.zip backup or fresh install)
# The backup at F:\...\mods\quant.ew.zip contains ewext.dll and all required files

# 2. Extract if needed:
Expand-Archive -Path "F:\SteamLibrary\steamapps\common\Noita\mods\quant.ew.zip" -DestinationPath "F:\SteamLibrary\steamapps\common\Noita\mods\" -Force
```

#### Merging Survival Changes

```powershell
# Copy ONLY the survival system files (don't overwrite the whole mod!)
xcopy /E /I /Y "D:\Code\noita-survival\noita_entangled_worlds-survival\noita_entangled_worlds-master\quant.ew\files\system\survival" "F:\SteamLibrary\steamapps\common\Noita\mods\quant.ew\files\system\survival"

# Then manually update init.lua to add the survival loading (see below)
```

#### Required init.lua Change

Add this block inside the `load_modules()` function (before the final `end`):

```lua
-- Survival Mode (optional)
if ctx.proxy_opt.survival_mode then
    ctx.load_system("survival")
    print("[Survival] Survival mode enabled")
end
```

#### Important Files NOT to Overwrite

These files come from the official release and should not be replaced:
- `ewext.dll` - Native extension (we don't build this)
- `NoitaPatcher/` folder - Patching system
- `files/version.lua` - Must match proxy version

> **Note:** Adjust the Noita path if your Steam library is in a different location.

---

### Full Build (Both Rust Components)

#### Version Compatibility (CRITICAL!)

The proxy checks GitHub for the release version. **You must use a version that exists on GitHub:**

```powershell
# Check available versions:
(Invoke-RestMethod "https://api.github.com/repos/IntQuant/noita_entangled_worlds/releases").tag_name | Select-Object -First 5
# As of Nov 2025: v1.6.2, v1.6.1, v1.6.0, v1.5.5, v1.5.4
```

Set version in `noita-proxy/Cargo.toml`:
```toml
[package]
name = "noita-proxy"
version = "1.6.2"  # Must match an existing GitHub release!
```

#### Build Commands

**Build BOTH from the same source to avoid protocol mismatches:**

```powershell
# Set CMake policy (required for audio dependencies)
$env:CMAKE_POLICY_VERSION_MINIMUM = "3.5"

# 1. Build ewext.dll (32-bit, runs inside Noita)
cd D:\noita_entangled_worlds-1.6.2\ewext
cargo build --release --target i686-pc-windows-msvc
# Output: D:\noita_entangled_worlds-1.6.2\ewext\target\i686-pc-windows-msvc\release\ewext.dll

# 2. Build noita-proxy.exe (64-bit, launcher)
cd D:\noita_entangled_worlds-1.6.2\noita-proxy
cargo build --release
# Output: D:\noita_entangled_worlds-1.6.2\noita-proxy\target\release\noita-proxy.exe
```

#### Troubleshooting Build Issues

**"CMake not found"**
```powershell
winget install Kitware.CMake
# Open new terminal after installing
```

**"Path too long" / FileTracker errors**
```powershell
# Move project to shorter path like D:\ew
```

**"cargo not found" after installing Rust**
```powershell
# Open a new terminal to refresh PATH
# Or manually refresh:
$env:Path = [System.Environment]::GetEnvironmentVariable("Path","Machine") + ";" + [System.Environment]::GetEnvironmentVariable("Path","User")
```

**Build hanging or file lock errors**
```powershell
# Kill any stale cargo processes
taskkill /IM cargo.exe /F
# Clean and rebuild
cargo clean
cargo build --release
```

---

### Deploying the Build

After building, you need to deploy all components:

```powershell
$srcPath = "D:\noita_entangled_worlds-1.6.2"
$noitaPath = "F:\SteamLibrary\steamapps\common\Noita"
$proxyPath = "C:\Users\$env:USERNAME\Documents\Noita-Multiplayer"

# 1. Copy ewext.dll to the mod folder (CRITICAL - must match proxy!)
Copy-Item -Force "$srcPath\ewext\target\i686-pc-windows-msvc\release\ewext.dll" "$noitaPath\mods\quant.ew\ewext.dll"

# 2. Copy the proxy exe (close proxy first!)
Copy-Item -Force "$srcPath\noita-proxy\target\release\noita-proxy.exe" "$proxyPath\noita_proxy.exe"

# 3. Copy the Steam API DLL (required!)
Copy-Item -Force "$srcPath\redist\steam_api64.dll" "$proxyPath\"

# 4. Create version file (MUST match Cargo.toml version!)
'return "1.6.2"' | Out-File -FilePath "$noitaPath\mods\quant.ew\files\version.lua" -Encoding ASCII -NoNewline
```

### Complete Workflow Summary

1. **Download v1.6.2 source** from GitHub releases (not master branch)
2. **Apply your Rust changes** (e.g., survival_mode setting in lib.rs and net.rs)
3. **Build ewext.dll** with `cargo build --release --target i686-pc-windows-msvc`
4. **Build noita-proxy.exe** with `cargo build --release`
5. **Deploy ewext.dll** to `Noita\mods\quant.ew\`
6. **Deploy noita-proxy.exe** to `Noita-Multiplayer\`
7. **Deploy steam_api64.dll** to `Noita-Multiplayer\`
8. **Copy survival Lua files** to `Noita\mods\quant.ew\files\system\survival\`
9. **Update init.lua** to load survival system when enabled
10. **Test!**

#### One-Liner Deploy Script

```powershell
# Full deployment after building (adjust paths as needed)
$version = "1.6.2"
$ewPath = "D:\ew"
$noitaPath = "F:\SteamLibrary\steamapps\common\Noita"
$proxyPath = "C:\Users\$env:USERNAME\Documents\Noita-Multiplayer"

Copy-Item -Force "$ewPath\noita-proxy\target\release\noita-proxy.exe" "$proxyPath\noita_proxy.exe"
Copy-Item -Force "$ewPath\redist\steam_api64.dll" "$proxyPath\"
Remove-Item -Recurse -Force "$noitaPath\mods\quant.ew" -ErrorAction SilentlyContinue
xcopy /E /I /Y "$ewPath\quant.ew" "$noitaPath\mods\quant.ew"
"return `"$version`"" | Out-File -FilePath "$noitaPath\mods\quant.ew\files\version.lua" -Encoding ASCII -NoNewline
Write-Host "Deployed v$version!"
```

---

### Testing

1. Start the proxy: `C:\Users\<username>\Documents\Noita-Multiplayer\noita_proxy.exe`
2. Create or join a lobby
3. Look for **"Survival Mode"** checkbox in settings (if you've added it)
4. Launch Noita
5. Enable the mod in Noita's mod menu
6. Start a new game

### Debugging

- Enable debug mode in proxy settings
- Check `%APPDATA%\..\LocalLow\Nolla_Games_Noita\logger.txt` for Lua errors
- Use `print()` in Lua - output goes to logger.txt
- Use `GamePrint()` for in-game messages

### Common Runtime Errors

**"Failed to download mod" (404 Not Found)**
- Your `Cargo.toml` version doesn't exist on GitHub
- Change to v1.6.2 or latest available release and rebuild

**Mod not loading / version mismatch**
- Ensure `version.lua` exists in `<Noita>/mods/quant.ew/files/`
- Contents must be `return "X.Y.Z"` matching your exe version

---

## Project Structure

```
noita-survival/
├── noita_entangled_worlds-master/
│   └── noita_entangled_worlds-master/
│       ├── noita-proxy/          # Rust proxy launcher
│       │   ├── src/
│       │   │   ├── lib.rs        # Main app + settings
│       │   │   └── net/
│       │   │       └── proxy_opt.rs
│       │   └── Cargo.toml
│       ├── quant.ew/             # Lua mod
│       │   ├── init.lua          # Main entry point
│       │   ├── settings.lua      # In-game settings
│       │   └── files/
│       │       ├── core/         # Core utilities
│       │       └── system/       # Feature modules
│       │           └── survival/ # NEW: Our survival system
│       └── ewext/                # Native Rust extension
├── tools/
│   └── noita_api/
│       └── out.lua               # Lua type definitions
├── SURVIVAL_MODE_IMPLEMENTATION_PLAN.md
└── DEV_SETUP.md                  # This file
```

---

## Useful Resources

### Official Wiki (Primary Reference)
- [Noita Wiki - Modding: Basics](https://noita.wiki.gg/wiki/Modding:_Basics) ⭐ **Start here**
- [Noita Wiki - Modding](https://noita.wiki.gg/wiki/Modding) - Main modding hub
- [Noita Wiki - Kammi](https://noita.wiki.gg/wiki/Kammi) - Reference for house item

### Community Tools
- [AutoLuaAPI](https://github.com/NathanSnail/AutoLuaAPI) - Lua type definitions for IDE autocomplete
- [noita_xml_xsd](https://github.com/NathanSnail/noita_xml_xsd) - XML schemas for validation

### Entangled Worlds Mod
- [Entangled Worlds GitHub](https://github.com/IntQuant/noita_entangled_worlds) - Source code
- [Noita Discord](https://discord.gg/noita) - #modding channel

### Wiki Navigation Quick Reference

The wiki has several key pages (navigate from Modding: Basics):

| Page | URL | Purpose |
|------|-----|---------|
| Basics | `/wiki/Modding:_Basics` | Directory structure, init.lua, hooks |
| Lua API | `/wiki/Modding:_Lua_API` | All Lua functions |
| Components | `/wiki/Modding:_Components` | XML component attributes |
| Materials | `/wiki/Modding:_Materials` | Custom material creation |
| Pixel Scenes | `/wiki/Modding:_Pixel_Scenes` | Building structures from PNGs |
| Using CMake | `/wiki/Modding:_Using_CMake` | Build automation |

### Key Documentation for Survival Mode

**For the House:**
- Pixel Scenes - Create structure from PNG
- Materials - Make walls indestructible
- EntityLoad - Spawn the structure

**For Backpack/Chest:**
- ItemComponent - Make it pickupable
- InteractableComponent - E-key interaction  
- VariableStorageComponent - Store spell data
- GUI functions - Custom inventory UI

**For Death/Respawn:**
- OnPlayerDied hook - Detect death
- EntitySetTransform - Teleport to house
- Inventory functions - Save/restore items

