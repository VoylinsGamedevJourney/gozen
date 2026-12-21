# GoZen Steam Workshop Guide (GoZen Module Garden)
This guide explains how to set up your development environment, create a GoZen module (`.gzmodule`), and upload/update it on Steam Workshop (**GoZen Module Garden**, App ID `4070440`) directly from the Godot Editor.

For general details on `GoZenModule` structure and custom audio processors (`AudioEffectProcessor`), see `modules/README.md`.

## Requirements
- **Godot 4.8** (matching `project.godot`, we always use the latest stable release of Godot);
- The GoZen project source;
- The **Steam Debug GDE** bundle (`GoZen_Steam_Debug_GDE.zip` from Codeberg Releases);
- **Steam** has to be running and you have to be logged into an account that has GoZen in the library;

## Development Environment
1. Download/clone the GoZen source repository;
1. Download `GoZen_Steam_Debug_GDE.zip` from the GoZen Codeberg Releases page;
1. Extract `GoZen_Steam_Debug_GDE.zip` into the **repository root** (the folder containing `src/` and `core/`);
1. Open `src/project.godot` in **Godot 4.8**;

> [!NOTE]
> **macOS only:** If macOS blocks the unsigned `.dylib` files, strip the quarantine attribute before opening Godot:
> ```bash
>   xattr -dr com.apple.quarantine bin/macos_arm64
> ```

## Creating a Module
1. Create a new folder inside `src/modules/` with a **unique lowercase name** using underscores instead of spaces, for example: `src/modules/my_cool_module/`;
1. Keep **all** scripts, shaders, scenes, icons, and resources used by your module inside that folder (`res://modules/my_cool_module/...`). Do not overwrite any files outside of your module directory;
1. Create a `module.tres` resource (`GoZenModule`) at the root of your module folder (`res://modules/my_cool_module/module.tres`) and fill in:
   - `name`: Display name shown in the Module Manager;
   - `description`: Short summary of what your module adds;
   - `author`: Your name or handle;
   - `version`: Version string (for example `1.0`, `1.1`). Increment this whenever you publish an update;
   - Content arrays (`custom_effects`, `custom_transitions`, `custom_themes`, `custom_panels`, `custom_scenes`) and optional `settings`;
1. Refer to existing built-in modules in `src/modules/` (such as `godot_themes`, `core_effects`, or `transform_advanced`) for resource setup examples;

> [!WARNING]
> Using spaces in file/folder names can cause issues certain users. Always replace spaces with underscores (`_`) to avoid issues.

### Security & Compatibility Guidelines
- **Uncompressed PCK only:** `.gzmodule` packages must be uncompressed Godot PCK archives. Always pack them using the **Workshop** tab in the editor or `res://modules/pack_modules.gd`;
- **Avoid flagged APIs when possible:** GoZen scans every Workshop `.gzmodule` with `PCKChecker` (`scripts/utils/pck_checker.gd`) before loading. Blocked/dangerous classes (`OS`, `Expression`, `GDScript`, `HTTPRequest`, `FileAccess`, `DirAccess`, etc.) and blocked extensions (native binaries/executables) will trigger a security warning popup for users;
- **No `steamcmd` needed:** Everything is packaged and uploaded from the Godot Editor;

## Packaging/uploading from the Godot Editor
1. Make sure the **Steam desktop client** is running and logged in;
1. Click the **Workshop** tab in the top main-screen bar (next to `2D`, `3D`, `Script`, and `Game`);
1. Click **Connect Steam** if Steam is not connected yet;
1. In the **Module & Package** section:
   - Select your module folder from the `res://modules/` dropdown and click **Pack Module** (this creates `<module_name>.gzmodule` in a clean staging directory and runs GoZen's security check on it), **or** click **Browse .gzmodule** to select an already-packed `.gzmodule` file;
1. In the **Workshop Item Details** section:
   - **Workshop Item ID:** Leave empty (or `0`) to create a brand-new Workshop item, or keep the saved ID to update an existing item;
   - **Title & Description:** Auto-filled from `module.tres` when packing (edit as desired);
   - **Visibility:** Start with ___Private___ while testing so only you can see and subscribe to it, then switch to **Public** when ready;
   - **Tags:** Select the categories matching your module (`Effects`, `Transitions`, `Themes`, `Panels`, `Scenes`) plus any extra comma-separated tags;
   - **Preview Image:** Select a PNG, JPG, or WEBP thumbnail (under 1 MB);
   - **Change Note:** Optional release note when updating an existing Workshop item;
1. Click **Create & Upload** (or **Update Item**);
1. If Steam asks you to accept the **Steam Workshop Legal Agreement**, click **Open Item on Steam** and accept the agreement on the item's Steam page so your item becomes visible and downloadable;

## Testing Your Module in GoZen
1. Open your item in the GoZen Module Garden (GoZen Steam workshop) and click **Subscribe**;
1. Launch the **Steam build** of GoZen;
1. Open **Preferences → Module Manager**;
   - GoZen automatically syncs subscribed Workshop items on startup and when refocusing the editor window;
   - Verify your module appears in the list, passes the security check cleanly, and works as expected;
