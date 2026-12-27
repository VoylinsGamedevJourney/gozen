# GoZen Modular System
The GoZen modular system is designed to allow developers and users to extend the editing experience and feel without having to alter the project's core source code. Modules can give you new UI panels, visual/audio effects, transitions, custom scenes (PCK clips), and UI themes.

## Module flow
### 1. Module Locations
Modules are loaded from two primary locations:
* **Built-in (Local):** `res://modules/` - Modules shipped with the editor;
* **User Installed (Global):** `user://modules/` - Modules installed by the user via `.gzmodule` files.

### 2. The `GoZenModule` Resource
Every module is defined by a `module.tres` file at its root, which uses the `GoZenModule` class. This resource acts as the config file for the module and contains:
- **Metadata:** `name`, `description`, `author`, `version`, and `settings`.
- **Content Arrays:**
    - `custom_panels`: Array of `GoZenModulePanel` (injects UI into the WorkspaceManager);
    - `custom_scenes`: Array of `GoZenModuleScene` (allows `.gzscene` clips to run custom Godot scenes on the timeline);
    - `custom_themes`: Array of `GoZenModuleTheme` (adds custom look-and-feel themes);
    - `custom_effects`: Array of `GoZenModuleEffect` (injects new Audio/Visual effects);
    - `custom_transitions`: Array of `GoZenModuleTransition` (injects custom transitions);
    - `translations`: Array of `Translation` resources (adds the necessary localization strings needed for localizing your module);

### 3. The Loading Pipeline (`ModuleManager.gd`)
During the editor's startup (`_enter_tree`), the `ModuleManager` autoload takes care of following tasks:
1. **Config Loading:** First it reads the `user://modules_config.json` file to check which user-installed modules are enabled/disabled;
1. **Package Mounting:** It iterates through the global user modules. If enabled, it uses `ProjectSettings.load_resource_pack()` to mount the `.gzmodule` into the virtual `res://` file system;
1. **Resource Scanning:** It scans `res://modules/` for any directories containing a `module.tres` file and stores them in memory;
1. **Registration:**
    - Panels are made available to `WorkspaceManager`;
    - Effects and Transitions are made available to `EffectsHandler`;
    - Themes are added to `Settings.custom_themes`;
    - Localizations are registered with `TranslationServer` (after `Settings` initializes the active language);

### 4. User Module Installation
Users can install external modules via the Module Manager UI (Preferences > Module manager). When a `.gzmodule` is selected:
1. The file is physically copied to `user://modules/`;
1. It is added to the `modules_config.json` and marked as enabled;
1. A restart is should not be required (but depends on the module and the functionality it adds);

### 5. Custom PCM Audio Effects
This section describes the custom PCM audio processor API. Modules can provide a GDScript audio processor for both playback and export without creating a native Godot AudioEffect. Existing native-only clips retain their normal
playback path. This is not an API of unmodified GoZen.

#### Creating an effect
Create a script extending `AudioEffectProcessor` under your module folder.
For example, `res://modules/example_audio/audio/gain_processor.gd`:

```gdscript
extends AudioEffectProcessor


func process_samples(left: PackedFloat32Array, right: PackedFloat32Array, _sample_rate: int, params: Dictionary[String, Variant]) -> void:
	var gain: float = db_to_linear(float(params.get("volume_db", 0.0)))
	for i: int in left.size():
		left[i] = clampf(left[i] * gain, -1.0, 1.0)
		right[i] = clampf(right[i] * gain, -1.0, 1.0)
```

Create an `Effect` resource and give it a unique ID, nickname and tooltip. Add an
`EffectParam` with ID `volume_db`, default `0.0`, suitable minimum/maximum and step.
Set `audio_processor` to a Resource using the script above; leave `audio_effect`
empty for a PCM-only effect.

Wrap the effect in a `GoZenModuleEffect` and include that wrapper in the module's
`GoZenModule.custom_effects` array in `module.tres`. Keep the script and resource
paths inside the module folder. Use the existing module packaging workflow described below in
[Exporting modules](#exporting-modules) to build a `.gzmodule`. Test using this patched host, not
an unmodified release. The patched host must provide `AudioEffectProcessor`.

#### Processor contract
- `initialize(sample_rate)` resets private DSP state for a new processing instance.
- `process_samples(left, right, sample_rate, params)` modifies normalized float
  channel arrays in place. Preserve sample count and return finite values.
- `process_pcm(audio_data, sample_rate, params)` is the default adapter: decode
  signed 16-bit interleaved stereo into float channels, run the processor and
  encode back into the same PCM layout. It clips output to the signed 16-bit
  range. Invalid output falls back to the input. Prefer overriding
  `process_samples` unless there is a specific need for a custom adapter.
- The sample rate is currently 44100 Hz. The parameter dictionary is keyed by
  `EffectParam.id` and evaluated once per video frame, relative to the clip start.
  Block lengths can vary by a sample due to timeline rounding.
- Processors are duplicated per slot; store delay/filter history on the instance
  and initialize it explicitly. Do not mutate static state or shared resources.
- Both export and preview execute the processor off the main thread. Do not
  manipulate the scene tree, UI, live project state or AudioServer from it.
  Avoid waiting, I/O and excessive allocation in the processing callback.

#### Processing flow
`AudioClipProcessor.prepare_audio()` resolves the timeline-sized source PCM using
native decoding, clip speed, pitch, padding and fades. `process_frame()` then
runs the supported per-frame effect chain using interpolated parameters and a
caller-owned processor dictionary. Existing pitch preparation occurs before the
per-frame chain. Preview and export use these same helpers.

Export keeps a processor dictionary for each active clip on a track; it processes
one video frame at a time, mixes tracks and passes audio to the existing encoder.

Preview uses `AudioPlayer` and `AudioClipPreviewJob`. A worker prepares source PCM
once per source key. Further workers process short ranges (nominally 100 ms at
normal speed). The main thread polls completed jobs and queues normalized stereo
frames into `AudioStreamGeneratorPlayback`, targeting roughly 180 ms of buffered
audio. The actual response time depends on playback speed and workload.

Parameter edits refresh a snapshot used for future jobs. Queued audio is not
retroactively changed. Source edits invalidate the source cache. Source revisions
and stream generations reject obsolete results; DSP state belongs to one worker
at a time and is returned on collection. Effect layout changes reset the processor
chain. Seeking and resynchronization reset stream history; pause also resets it.

#### Where to read the implementation
| Script (relative to `src/`) | Responsibility |
| --- | --- |
| `scripts/classes/audio_effect_processor.gd` | Module-facing DSP contract and PCM adapter |
| `scripts/classes/audio_clip_processor.gd` | Shared source preparation, effect dispatch and frame offsets |
| `scripts/classes/audio_clip_preview_job.gd` | Worker snapshots, processing, cancellation and collection |
| `scripts/classes/audio_player.gd` | Native/PCM selection, caching, buffering and synchronization |
| `scripts/classes/effect.gd` | Optional processor resource and copying |
| `scripts/autoloads/module_manager.gd` | Audio effect registration |
| `scripts/autoloads/render_manager.gd` | Shared export calls and per-clip state |
| `scripts/autoloads/editor_core.gd` | Main-thread polling and invalidation |

#### Limitations and testing
- Native-only module effects still require a PCM processor for export. On a PCM
  clip such effects run afterward on the native preview bus, not in the shared
  export chain. Mixed chains are therefore not guaranteed to match.
- Source decoding still prepares the full clip and consumes memory proportional
  to its duration. Preview DSP is buffered, not a native audio-thread callback.
- Fixed-length processing does not extend tails beyond clip boundaries. Seeking
  resets history rather than reconstructing all previous samples.
- PCM conversion is performed per custom effect. Expensive FFT, lookahead or
  whole-clip algorithms may need additional buffering or adaptation.
- Test playback/export parity, parameter edits, keyframes, bypass, ordering,
  seeking, long clips, multiple tracks and persistent delay/reverb state. The
  current API does not guarantee arbitrary native effects or exact seek parity.

### 6. Localization
Modules can ship their own `Translation` resources so module metadata, settings, effects, transitions, scenes, custom panel UIs, ... all match the user's selected editor language.

#### Adding translations to a module
1. Place your translation files inside your module folder, for example `res://modules/my_module/translations/ja.po` (`.po`, `.mo`, or Godot `.csv` / `.translation` files are supported);
1. Make sure Godot has imported the files so their `.import` / `.translation` resources are generated before packing;
1. Open your `module.tres` (`GoZenModule`) in the Godot Inspector and add the imported `Translation` resources to `custom_translations`;

`ModuleManager` registers custom `translations` with `TranslationServer` on startup, when a module or `.gzscene` is loaded, and removes them if the module is updated or deleted.

## The creation of modules
To create a module you need to add a folder to the modules folder with the name you want your module to have (make certain that there are no spaces, replace spaces with '_'). Inside of that folder have a GoZenModule resource which is called `module.tres`. For knowing how the module system works, take a look at the existing modules.

### Exporting modules
To create `.gzmodule` (or `.gzscene` for scene-only packages) files to share with people, use the `pack_modules.gd` script for this. Inside of the export variables you have to add the name of your module folder, then from the Godot file manager right click the script and press `run`. This packs your defined modules into the main repo folder inside of a subfolder called `modules`, people can load these modules through the step described above "User Module Installation".
