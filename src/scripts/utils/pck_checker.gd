@tool
class_name PCKChecker


enum Type { MODULE, SCENE }


const PCK_MAGIC: int = 0x43504447 # "GDPC"

const PACK_DIR_ENCRYPTED: int = 1 << 0
const PACK_SPARSE_BUNDLE: int = 1 << 2
const PACK_FILE_ENCRYPTED: int = 1 << 0
const PACK_FILE_REMOVAL: int = 1 << 1

#region Extensions + classes variables.
const ALLOWED_EXTENSIONS: PackedStringArray = [
		"gd", "tres", "tscn", "glsl", "gdshader", "import", "uid", "png",
		"webp", "jpg", "jpeg", "svg", "ttf", "otf", "woff", "woff2", "wav",
		"ogg", "mp3", "md", "txt", "json", "po", "mo", "csv", "translation", ]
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
const DANGEROUS_CLASSES: PackedStringArray = [
		"FileAccess", "DirAccess", "Engine", "ClassDB", "ProjectSettings",
		"ResourceUID", "DisplayServer", "GDExtensionManager",
		"ResourceLoader", "ResourceSaver", "Marshalls", "DataManager", ]
#endregion



## If the array is empty, no issues were detected. If there were any issues,
## the structure is as follows:
## Even lines: The warning of what might be dangerouse or blocked.
## Un-even lines: The line where it appears together with 2 lines above it and
## 2 lines bellow it.
static func submit(pck_path: String) -> PackedStringArray:
	var pck_file: FileAccess = FileAccess.open(pck_path, FileAccess.READ)
	if pck_file == null:
		return PackedStringArray([String(TranslationServer.translate("Could not open PCK file: %s")) % pck_path, ""])
	var pck_file_length: int = pck_file.get_length()
	if pck_file_length < 104 or pck_file.get_32() != PCK_MAGIC:
		pck_file.close()
		return PackedStringArray([String(TranslationServer.translate("Invalid PCK file header: %s")) % pck_path, ""])

	# We need to go past this meta-data first.
	var format_version: int = pck_file.get_32()
	var _version: PackedInt32Array = [
			pck_file.get_32(),
			pck_file.get_32(),
			pck_file.get_32()]
	var pck_flags: int = pck_file.get_32()
	var file_base_offset: int = pck_file.get_64()
	if (pck_flags & PACK_DIR_ENCRYPTED) != 0: # PCK is encrypted.
		pck_file.close()
		return PackedStringArray([String(TranslationServer.translate("PCK directory is encrypted and cannot be inspected.")), ""])

	if (pck_flags & PACK_SPARSE_BUNDLE) != 0:
		pck_file.close()
		return PackedStringArray([String(TranslationServer.translate("Sparse bundle PCK cannot be inspected.")), ""])

	if format_version != 4: # PCK v4 (4.6+ is required).
		pck_file.close()
		return PackedStringArray([String(TranslationServer.translate("PCK is made with an older version of Godot.")), ""])

	var directory_offset: int = pck_file.get_64()
	if directory_offset < 104 or directory_offset >= pck_file_length:
		pck_file.close()
		return PackedStringArray([String(TranslationServer.translate("Invalid PCK directory offset: %s")) % pck_path, ""])

	pck_file.seek(directory_offset)
	var file_count: int = pck_file.get_32()

	# Build a list of all the files inside the pck.
	var entries: Array[Dictionary] = []
	for entry_index: int in file_count:
		var path_length: int = pck_file.get_32()
		if path_length <= 0 or pck_file.get_position() + path_length > pck_file_length:
			pck_file.close()
			return PackedStringArray([String(TranslationServer.translate("Corrupted PCK directory entry in: %s")) % pck_path, ""])

		var path_buffer: PackedByteArray = pck_file.get_buffer(path_length)
		var null_byte_index: int = path_buffer.find(0)
		if null_byte_index != -1:
			path_buffer = path_buffer.slice(0, null_byte_index)
		var entry_path: String = path_buffer.get_string_from_utf8()

		var file_offset: int = pck_file.get_64()
		var file_size: int = pck_file.get_64()
		var _file_md5: PackedByteArray = pck_file.get_buffer(16) # Might be useful in the future.
		var entry_flags: int = pck_file.get_32()
		entries.append({
				"path": entry_path,
				"offset": file_base_offset + file_offset,
				"size": file_size,
				"flags": entry_flags })

	# We create the regex stuff for each entry.
	var blocked_extension_regex: RegEx = RegEx.new()
	var blocked_class_regex: RegEx = RegEx.new()
	var dangerous_class_regex: RegEx = RegEx.new()
	var blocked_extension_issues: PackedStringArray = PackedStringArray()
	var blocked_class_issues: PackedStringArray = PackedStringArray()
	var dangerous_class_issues: PackedStringArray = PackedStringArray()

	blocked_extension_regex.compile("(?i)\\.(%s)$" % "|".join(BLOCKED_EXTENSIONS))
	blocked_class_regex.compile("\\b(%s)\\b" % "|".join(BLOCKED_CLASSES))

	var dangerous_classes: PackedStringArray = PackedStringArray()
	for dangerous_class_name: String in DANGEROUS_CLASSES:
		if dangerous_class_name not in BLOCKED_CLASSES:
			dangerous_classes.append(dangerous_class_name)
	if not dangerous_classes.is_empty():
		dangerous_class_regex.compile("\\b(%s)\\b" % "|".join(dangerous_classes))

	# We need to check for Blocked extensions first (and encryption).
	for entry: Dictionary in entries:
		var entry_path: String = str(entry["path"])
		if ((entry["flags"] as int) & PACK_FILE_ENCRYPTED) != 0:
			blocked_extension_issues.append(String(TranslationServer.translate("Encrypted file cannot be inspected: %s")) % entry_path)
			blocked_extension_issues.append(entry_path)
		elif blocked_extension_regex.search(entry_path) != null:
			blocked_extension_issues.append(String(TranslationServer.translate("Blocked file extension detected: %s")) % entry_path)
			blocked_extension_issues.append(entry_path)

	# Followed by blocked and dangerous classes.
	for entry: Dictionary in entries:
		var entry_path: String = str(entry["path"])
		var entry_flags: int = entry["flags"] as int
		var entry_offset: int = entry["offset"] as int
		var entry_size: int = entry["size"] as int
		if (entry_flags & (PACK_FILE_ENCRYPTED | PACK_FILE_REMOVAL)) != 0 or entry_size <= 0:
			continue
		if entry_offset < 0 or entry_offset + entry_size > pck_file_length:
			continue

		var extension: String = entry_path.get_extension().to_lower()
		if extension not in ["gd", "tscn", "tres"]:
			continue

		pck_file.seek(entry_offset)
		var content_bytes: PackedByteArray = pck_file.get_buffer(entry_size)
		var file_lines: PackedStringArray = content_bytes.get_string_from_utf8().split("\n")
		for line_index: int in file_lines.size():
			var line_text: String = file_lines[line_index]
			var blocked_match: RegExMatch = blocked_class_regex.search(line_text)
			if blocked_match != null:
				blocked_class_issues.append(String(TranslationServer.translate("Blocked class '%s' found in '%s' (line %d).")) % [
						blocked_match.get_string(1), entry_path, line_index + 1])
				blocked_class_issues.append(_build_line_context(file_lines, line_index))

			if not dangerous_classes.is_empty():
				var dangerous_match: RegExMatch = dangerous_class_regex.search(line_text)
				if dangerous_match != null:
					dangerous_class_issues.append(String(TranslationServer.translate("Dangerous class '%s' found in '%s' (line %d).")) % [
							dangerous_match.get_string(1), entry_path, line_index + 1])
					dangerous_class_issues.append(_build_line_context(file_lines, line_index))
	pck_file.close()

	var all_issues: PackedStringArray = PackedStringArray()
	all_issues.append_array(blocked_extension_issues)
	all_issues.append_array(blocked_class_issues)
	all_issues.append_array(dangerous_class_issues)
	return all_issues


static func _build_line_context(file_lines: PackedStringArray, target_line_index: int) -> String:
	var start_line_index: int = maxi(0, target_line_index - 2)
	var end_line_index: int = mini(file_lines.size() - 1, target_line_index + 2)
	var context_lines: PackedStringArray = PackedStringArray()
	for current_line_index: int in range(start_line_index, end_line_index + 1):
		context_lines.append("%d: %s" % [current_line_index + 1, file_lines[current_line_index]])
	return "\n".join(context_lines)
