class_name RequestClipResize
## This class is also used for speed requests!


var clip: ClipData = null

var from_end: bool = false
var resize_amount: int = 0

# For speeding clips up/down.
var override_preserve_pitch: bool = false
var preserve_pitch: bool = false
