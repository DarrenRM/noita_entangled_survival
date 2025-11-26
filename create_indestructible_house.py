#!/usr/bin/env python3
"""
Script to create an indestructible version of the Kammi house (safe_haven).

This script:
1. Reads the original safe_haven.png from noitadata-main
2. Replaces wood material colors with our custom indestructible material colors
3. Saves the modified PNG to our mod folder

Material wang_colors (format: ARGB hex):
- wood_static: ff413F24 (dark wood used in safe_haven)
- wood: ff613e00 (regular wood)
- wood_wall: ff644600

Our custom materials:
- survival_wood_indestructible: ffAA5500
- survival_wood_dark_indestructible: ffAA5501
"""

from PIL import Image
import os
import shutil

# Paths
SCRIPT_DIR = os.path.dirname(os.path.abspath(__file__))
NOITADATA_DIR = os.path.join(SCRIPT_DIR, "noitadata-main", "noitadata-main", "data", "biome_impl")
MOD_DIR = os.path.join(SCRIPT_DIR, "noita_entangled_worlds-survival", "noita_entangled_worlds-master", 
                       "quant.ew", "files", "system", "survival", "biome_impl")

# Source files
SAFE_HAVEN_PNG = os.path.join(NOITADATA_DIR, "safe_haven.png")
SAFE_HAVEN_VISUAL_PNG = os.path.join(NOITADATA_DIR, "safe_haven_visual.png")
SAFE_HAVEN_BACKGROUND_PNG = os.path.join(NOITADATA_DIR, "safe_haven_background.png")

# Color mappings (RGBA format for PIL)
# Original wood colors -> Our indestructible wood colors
# Note: wang_color is ARGB, but PIL uses RGBA, so we need to convert
# ff413F24 (ARGB) -> (0x41, 0x3F, 0x24, 0xFF) (RGBA)
COLOR_REPLACEMENTS = {
    # wood_static (dark wood) -> survival_wood_indestructible
    (0x41, 0x3F, 0x24, 0xFF): (0xAA, 0x55, 0x00, 0xFF),
    # Also catch slight variations that might exist
    (0x41, 0x3F, 0x24, 0xFE): (0xAA, 0x55, 0x00, 0xFF),
    
    # wood -> survival_wood_indestructible (in case it's used)
    (0x61, 0x3E, 0x00, 0xFF): (0xAA, 0x55, 0x00, 0xFF),
    
    # wood_wall -> survival_wood_indestructible
    (0x64, 0x46, 0x00, 0xFF): (0xAA, 0x55, 0x00, 0xFF),
}

def replace_colors(image_path, output_path, color_map):
    """Replace colors in an image according to the color map."""
    if not os.path.exists(image_path):
        print(f"  Warning: Source file not found: {image_path}")
        return False
    
    img = Image.open(image_path).convert("RGBA")
    pixels = img.load()
    width, height = img.size
    
    replaced_count = 0
    colors_found = set()
    
    for y in range(height):
        for x in range(width):
            pixel = pixels[x, y]
            colors_found.add(pixel)
            
            if pixel in color_map:
                pixels[x, y] = color_map[pixel]
                replaced_count += 1
    
    # Save the modified image
    os.makedirs(os.path.dirname(output_path), exist_ok=True)
    img.save(output_path)
    
    print(f"  Replaced {replaced_count} pixels")
    print(f"  Unique colors found: {len(colors_found)}")
    
    # Print all colors found for debugging
    print(f"  Colors in image:")
    for color in sorted(colors_found):
        r, g, b, a = color
        print(f"    RGBA({r:02X}, {g:02X}, {b:02X}, {a:02X}) - count: {sum(1 for py in range(height) for px in range(width) if pixels[px, py] == color) if replaced_count == 0 else '?'}")
    
    return True

def main():
    print("=" * 60)
    print("Creating Indestructible Kammi House")
    print("=" * 60)
    
    # Create output directory
    os.makedirs(MOD_DIR, exist_ok=True)
    
    # Process safe_haven.png (material layout)
    print("\n1. Processing safe_haven.png (material layout)...")
    output_path = os.path.join(MOD_DIR, "safe_haven_indestructible.png")
    replace_colors(SAFE_HAVEN_PNG, output_path, COLOR_REPLACEMENTS)
    
    # Copy visual and background PNGs (these don't need color changes)
    print("\n2. Copying safe_haven_visual.png...")
    if os.path.exists(SAFE_HAVEN_VISUAL_PNG):
        shutil.copy(SAFE_HAVEN_VISUAL_PNG, os.path.join(MOD_DIR, "safe_haven_visual.png"))
        print("  Copied successfully")
    else:
        print("  Warning: File not found")
    
    print("\n3. Copying safe_haven_background.png...")
    if os.path.exists(SAFE_HAVEN_BACKGROUND_PNG):
        shutil.copy(SAFE_HAVEN_BACKGROUND_PNG, os.path.join(MOD_DIR, "safe_haven_background.png"))
        print("  Copied successfully")
    else:
        print("  Warning: File not found")
    
    print("\n" + "=" * 60)
    print("Done! Files created in:")
    print(f"  {MOD_DIR}")
    print("\nNext steps:")
    print("1. Create the entity XML that references these PNGs")
    print("2. Register the custom materials in init.lua")
    print("3. Override the safe_haven item to spawn our building")
    print("=" * 60)

if __name__ == "__main__":
    main()

