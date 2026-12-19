extends ColorRect


const CHRISTMAS_SHADER_PATH: String = "uid://dn2fjsgpdstnl"

# For periods use MONTH * 100 + DAY.
const CHRISTMAS_START: int = 1219
const CHRISTMAS_END: int = 0107



func _ready() -> void:
	var date: Dictionary = Time.get_date_dict_from_system()
	var current_date: int = date.month * 100 + date.day

	# Check for Christmas.
	# NOTE: For other periods which don't cross year boundary use "and".
	if current_date >= CHRISTMAS_START or current_date <= CHRISTMAS_END:
		material = ShaderMaterial.new()
		material.set("shader", load(CHRISTMAS_SHADER_PATH))
