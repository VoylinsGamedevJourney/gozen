# GoZen

[![Project Status: Beta](https://img.shields.io/badge/Status-Beta-purple.svg)](https://codeberg.org/gozen/gozen/releases)
[![Discord](https://img.shields.io/discord/1120566516899926068?label=Discord&logo=discord&logoColor=white)](https://discord.gg/BdbUf7VKYC)
[![License: GPL v3](https://img.shields.io/badge/License-GPLv3-blue.svg)](https://www.gnu.org/licenses/gpl-3.0)

<img src="./assets/logo.svg" alt="GoZen Logo" width="200"/>

*The Minimalist Video Editor*


![screenshot of GoZen startup UI](./assets/screenshots/start_screen.png)

## What is GoZen?
GoZen is a modern, lightweight, stable, minimalistic, and performant open-source video editor with simplicity in mind. Built using the Godot game engine for everyday creators, hobbyists, and semi-professionals in mind. GoZen aims to provide a focused video editing experience without the complexity that comes with other traditional NLE's (Non-Linear Editors). It is primarily developed for Linux, but includes support for Windows and MacOS.

Visit the [GoZen project site](https://gozen.voylin.com/) for more information and updates. _(The website is still a WIP as I am trying to focus on the main project first.)_

## Features
- Smooth video playback;
- Fast rendering & fast seeking;
- Designed with stability in mind;
- Cross-platform (Linux, Windows);
- Clean, minimalist, but usable UI;
- Support for all codecs (which FFmpeg supports);
- No bloatware, no gathering of data, and no account required;
- Unified timeline (no separation between audio and visual tracks);

## UI overview
![screenshot of GoZen editor UI](./assets/screenshots/alpha_02.jpg)
The top left displays your media pool, listing your files by typne and alphabetically. In the top center you have your video project playback itself with on the right of that your effects panel.

On the bottom you have your timeline with on the right your audio meter to check if your audio is clipping or not.

## Installation / Download
GoZen is available on following platforms:
- [Itch.io](https://voylin.itch.io/gozen);
- [Steam](https://store.steampowered.com/app/4070440/GoZen/);
- [Aur](https://aur.archlinux.org/packages/gozen);

### Lite/demo version on Itch.io + Steam
If you just need a simple video editor experience and don't want to go through the trouble of compiling everything yourself, you can head over to [Itch.io](https://voylin.itch.io/gozen) and [Steam](https://store.steampowered.com/app/4070440/GoZen/) to download the Lite/Demo version.

The biggest difference is that you can't expand the editor with modules, no proxy support, and no project packing (feature to automatically zip projects after you're done with them). You'll still have access to use Scene files which are Godot scene's that you can drag into your projects together with all the other necessary tools to comfortably edit videos with.

### Building from source
Before you start building from source you'll need to ensure you have following dependencies installed on your system (names can vary depending on the distro you're using):
- **Compiler:** `gcc`/`clang` and `g++`/`clang++`;
- **Build tools:** `CMake`, `Ninja`, `NASM`, `Meson`, `SCons`, and `Python` (version 3.10+);
- **Git tools:** `git` and `git-svn`;
- **System libraries:** `dav1d`, `SVT-AV1`, `NUMA`, `VA-API`, `VDPAU`, `X11` and `bzip2`.

First of all, you'll need to run the python script in the root of the project `build.py`, just follow the instructions and it should compile without issues (on both Linux, Windows, and MacOS). From there you can just open the GoZen project from Godot and you're good to go to use/export the project from there.

> [!NOTE]
> You will need `git-svn` in order to compile! It's in the list of requirements but people tend to miss it.

## Scene clips
For the creation of Scene clips, use this repo: https://codeberg.org/gozen/module_template

## Modules
For the creation of UI/effects/transitions/theme modules, please refer to [the module README.md file](./src/modules/README.md).

## Contributing
We welcome contributions to GoZen wether it's reporting bugs, suggesting features, submitting code, ... all help is appreciated.

Please read our [Contributing Guide](./CONTRIBUTING.md) for more details on how to get involved.

Join our [Discord server](https://discord.gg/BdbUf7VKYC) to discuss the GoZen project and ask questions!

### Localization
We need contributors for the localization of GoZen, more info can be found in [the translation README](./src/translations/README.md)

## Support the project ❤️
GoZen is an open-source project developed by me, Voylin. I'm a stay-at-home dad and my time is limited as I'm trying to make it financially work to keep working from home.

If you find GoZen useful and would like to give me more time and resources to work on this project, you can financially support me through [my Ko-fi page](https://ko-fi.com/voylin).

## About GoZen
I named the editor GoZen, **Go** comes from Godot and **Zen** from ... zen. The name implies that the video editor is made in Godot, and that it's a _zen-like_ experience to use. 午前 (Gozen) also means morning in Japanese, that's why the logo represents a rising sun.

I'm a morning person and seeing/feeling the sunrise each morning always makes me feel like I'll have a productive day, so the meaning of GoZen for me links to being productive and having a zen experience whilst editing videos.

## License
The project is licensed under the [GPLv3 license](./LICENSE). FFmpeg is being used which has it's own license as well, for compiling FFmpeg we use the `--enable-gpl3` flag.

> This software uses libraries from the FFmpeg project under the LGPLv2.1
> Other libraries used may come with their own specific licenses so be sure to check before forking the project and/or using code from this project to see if it can be used with your project license.

## Support me and GoZen
- [My Ko-fi page](https://ko-fi.com/voylin);
- [My Patreon page](https://patreon.com/voylin)
