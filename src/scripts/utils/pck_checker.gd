class_name PCKChecker


enum Type { MODULE, SCENE }


const PCK_MAGIC: int = 0x43504447 # "GDPC"

const PACK_DIR_ENCRYPTED: int = 1 << 0
const PACK_FILE_ENCRYPTED: int = 1 << 0

#region Extensions + classes variables.
const ALLOWED_EXTENSIONS: PackedStringArray = [
		"gd", "tres", "tscn", "glsl", "gdshader", "import", "uid", "png",
		"webp", "jpg", "jpeg", "svg", "ttf", "otf", "woff", "woff2", "wav",
		"ogg", "mp3", "md", "txt", "json", ]
const BLOCKED_EXTENSIONS: PackedStringArray = [
		"gdc", "gde", "gdextension", "dll", "so", "dylib", "framework", "wasm",
		"exe", "bat", "cmd", "sh", "ps1", "vbs", "py", "js", ]
const BLOCKED_CLASSES: PackedStringArray = [
		"OS", "Expression", "GDScript", "GDExtension", "GDExtensionManager",
		"JavaScriptBridge", "JavaClassWrapper",
		"HTTPRequest", "HTTPClient", "StreamPeerTCP", "StreamPeerTLS",
		"PacketPeerUDP", "UDPServer", "TCPServer", "WebSocketPeer",
		"ENetMultiplayerPeer", "WebRTCPeerConnection", "WebRTCMultiplayerPeer",
		"MultiplayerAPI", "MultiplayerSpawner", "MultiplayerSynchronizer", "IP",
		"ZIPPacker", "PCKPacker", ]
## Not blocked, but requires extra checking.
const DANGEROUSE_CLASSES: PackedStringArray = [
		"OS", "FileAccess", "DirAccess", "Engine", "ClassDB",
		"ProjectSettings", "ResourceUID", "DisplayServer",
		"GDExtensionManager", "JavaScriptBridge", "JavaClassWrapper",
		"ResourceLoader", "ResourceSaver", "Marshalls", "DataManager", ]
#endregion
