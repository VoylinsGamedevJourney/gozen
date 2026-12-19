class_name URL

const SITE: String = "https://gozen.voylin.com"
const STEAM: String = "https://store.steampowered.com/app/4070440/GoZen/"
const STEAM_WORKSHOP: String = "https://steamcommunity.com/app/4070440/workshop/"
const MODULES_ITCH: String = "https://voylin.itch.io/gozen-modules"
const MANUAL: String = "https://gozen.voylin.com/manual"
const TUTORIALS: String = "https://www.youtube.com/@GoZenVideoEditor" # TODO: Point at playlist.

const YOUTUBE: String = "https://www.youtube.com/@GoZenVideoEditor"
const DISCORD: String = "https://discord.gg/BdbUf7VKYC"

const BUGS: String = "https://codeberg.org/gozen/gozen/issues"
const REPO: String = "https://codeberg.org/gozen/gozen"
const LICENSE: String = "https://codeberg.org/gozen/gozen/raw/branch/master/LICENSE"
const RELEASES: String = "https://codeberg.org/gozen/gozen/releases"
const MODULE_TEMPLATE: String = "https://codeberg.org/gozen/module_template"



static func open_repo() -> void: OS.shell_open(REPO)
static func open_gozen() -> void: OS.shell_open(SITE) ## GoZen site.
static func open_manual() -> void: OS.shell_open(MANUAL)
static func open_license() -> void: OS.shell_open(LICENSE)
static func open_youtube() -> void: OS.shell_open(YOUTUBE)
static func open_discord() -> void: OS.shell_open(DISCORD)
static func open_releases() -> void: OS.shell_open(RELEASES)
static func open_tutorials() -> void: OS.shell_open(TUTORIALS)
static func open_report_bugs() -> void: OS.shell_open(BUGS)
static func open_module_repo() -> void: OS.shell_open(MODULE_TEMPLATE)
static func open_modules_itch() -> void: OS.shell_open(MODULES_ITCH)


static func open_steam_workshop() -> void:
	if OS.has_feature("steam") and ModuleManager.open_steam_workshop_overlay(STEAM_WORKSHOP):
		return
	OS.shell_open(STEAM_WORKSHOP)
