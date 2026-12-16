## Worker job for preparing clip source PCM or processing a short range of video frames.
## The main thread collects completed results before accessing their mutable data.
class_name AudioClipPreviewJob
extends RefCounted


## Jobs that are no longer needed but may still be running. Main thread only.
static var _retired_jobs: Array[AudioClipPreviewJob] = []


var task_id: int = -1
## Prepared source PCM, populated only by a source job.
var audio_data: PackedByteArray = []
## Processed stereo frames ready for AudioStreamGeneratorPlayback.
var samples: PackedVector2Array = []
## State of the effect chain. Ownership passes to the worker until collection.
var processors: Dictionary = {}
## Absolute timeline frame range; end_frame is exclusive.
var first_frame: int = -1
var end_frame: int = -1
var preparing_source: bool = false
var success: bool = false

var _source: PackedByteArray = []
var _clip: ClipData
var _info: Dictionary
var _framerate: float
var _peak_db: float
var _cancelled: bool = false
var _mutex: Mutex = Mutex.new()



#--- Retired jobs ---

## Request cancellation without blocking the editor while the task is running.
static func retire(job: AudioClipPreviewJob) -> void:
	job.cancel()
	if job.is_complete():
		job.collect()
	else:
		_retired_jobs.append(job)


## Reap completed retired tasks from the main thread.
static func collect_retired() -> void:
	for i: int in range(_retired_jobs.size() - 1, -1, -1):
		var job: AudioClipPreviewJob = _retired_jobs[i]
		if not job.is_complete(): continue
		job.collect()
		_retired_jobs.remove_at(i)


## Join any remaining retired tasks during editor shutdown.
static func finish_retired() -> void:
	# Only called when closing the editor.
	for job: AudioClipPreviewJob in _retired_jobs:
		job.collect()
	_retired_jobs.clear()


#--- Preview processing ---

## Copy the clip data used by the worker, including effect resources and keyframes.
## Resolve file information and peak values on the main thread before starting a job.
static func snapshot(clip: ClipData) -> ClipData:
	var copy: ClipData = ClipData.new()
	copy.start = clip.start
	copy.begin = clip.begin
	copy.duration = clip.duration
	copy.speed = clip.speed
	copy.preserve_pitch = clip.preserve_pitch
	copy.effects = ClipEffects.new()
	copy.effects.fade_audio = clip.effects.fade_audio
	for effect: Effect in clip.effects.audio:
		copy.effects.audio.append(effect.deep_copy())
	return copy


## Start a worker that decodes and prepares the source without custom per-frame DSP.
func start_source(clip_snapshot: ClipData, info: Dictionary, framerate: float) -> void:
	preparing_source = true
	_clip = clip_snapshot
	_info = info.duplicate(true)
	_framerate = framerate
	task_id = WorkerThreadPool.add_task(_prepare_source, false, "Audio preview source")


## Process a half-open timeline range from cached source PCM.
## State is transferred to this job and returned when collect() finishes.
func start_blocks(clip_snapshot: ClipData, source: PackedByteArray, framerate: float, peak_db: float, from_frame: int, to_frame: int, state: Dictionary) -> void:
	# The main thread does not touch the snapshot or processor state while this task runs.
	_clip = clip_snapshot
	_source = source
	_framerate = framerate
	_peak_db = peak_db
	first_frame = from_frame
	end_frame = to_frame
	processors = state
	task_id = WorkerThreadPool.add_task(_process_blocks, true, "Audio preview blocks")


## Poll without waiting for the worker.
func is_complete() -> bool:
	return task_id < 0 or WorkerThreadPool.is_task_completed(task_id)


## Request cooperative cancellation; the current native decode may still finish.
func cancel() -> void:
	_mutex.lock()
	_cancelled = true
	_mutex.unlock()


## Release the task and publish its result. Normally call only when is_complete().
func collect() -> void:
	if task_id < 0: return
	if WorkerThreadPool.wait_for_task_completion(task_id):
		push_error("Couldn't collect audio clip preview!")
		audio_data.clear()
		samples.clear()
		success = false
	task_id = -1


## Read the cancellation flag safely from either thread.
func _is_cancelled() -> bool:
	_mutex.lock()
	var cancelled: bool = _cancelled
	_mutex.unlock()
	return cancelled


## Worker entry point for source preparation.
func _prepare_source() -> void:
	if _is_cancelled(): return
	var source: PackedByteArray = AudioClipProcessor.prepare_audio(_clip, _info, _framerate)
	if _is_cancelled(): return
	audio_data = source
	success = not source.is_empty()


## Worker entry point for processing consecutive video frames and converting to stereo floats.
func _process_blocks() -> void:
	if _is_cancelled(): return
	var first_byte: int = AudioClipProcessor.get_frame_byte_offset(first_frame, _clip.start, _framerate)
	var last_byte: int = AudioClipProcessor.get_frame_byte_offset(end_frame, _clip.start, _framerate)
	if first_byte < 0 or last_byte > _source.size() or first_byte >= last_byte:
		push_error("Invalid PCM preview block boundaries!")
		return

	var output: PackedVector2Array = []
	if output.resize((last_byte - first_byte) >> 2):
		push_error("Couldn't allocate PCM preview blocks!")
		return

	# Use the same per-frame byte ranges as export, even when frame lengths differ.
	var output_index: int = 0
	for frame_nr: int in range(first_frame, end_frame):
		if _is_cancelled(): return
		var start_byte: int = AudioClipProcessor.get_frame_byte_offset(frame_nr, _clip.start, _framerate)
		var end_byte: int = AudioClipProcessor.get_frame_byte_offset(frame_nr + 1, _clip.start, _framerate)
		if start_byte == end_byte: continue
		var frame_audio: PackedByteArray = _source.slice(start_byte, end_byte)
		frame_audio = AudioClipProcessor.process_frame(frame_audio, _clip, frame_nr, _framerate, processors, _peak_db)
		if frame_audio.size() != end_byte - start_byte:
			push_error("Audio effects must preserve the PCM frame count!")
			return
		# The generator expects normalized Vector2 samples instead of packed PCM bytes.
		for offset: int in range(0, frame_audio.size(), 4):
			output[output_index] = Vector2(float(frame_audio.decode_s16(offset)), float(frame_audio.decode_s16(offset + 2))) / 32768.0
			output_index += 1

	if _is_cancelled(): return
	samples = output
	success = output_index == output.size()
