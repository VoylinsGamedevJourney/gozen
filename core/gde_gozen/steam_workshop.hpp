#pragma once

#ifdef GOZEN_STEAM_ENABLED

#include <godot_cpp/classes/ref_counted.hpp>
#include <godot_cpp/core/class_db.hpp>
#include <godot_cpp/variant/dictionary.hpp>
#include <godot_cpp/variant/packed_int64_array.hpp>
#include <godot_cpp/variant/packed_string_array.hpp>
#include <godot_cpp/variant/string.hpp>
#include <godot_cpp/variant/utility_functions.hpp>
#include <steam/steam_api.h>


using namespace godot;


class SteamWorkshop : public RefCounted {
	GDCLASS(SteamWorkshop, RefCounted);

  private:
	bool initialized = false;
	uint32 app_id = 0;
	UGCUpdateHandle_t current_update_handle = k_UGCUpdateHandleInvalid;
	PublishedFileId_t current_update_file_id = k_PublishedFileIdInvalid;

	STEAM_CALLBACK_MANUAL(SteamWorkshop, _on_item_installed, ItemInstalled_t, callback_item_installed);
	STEAM_CALLBACK_MANUAL(SteamWorkshop, _on_download_item_result, DownloadItemResult_t, callback_download_item_result);
	STEAM_CALLBACK_MANUAL(SteamWorkshop, _on_item_subscribed, RemoteStoragePublishedFileSubscribed_t,
						  callback_item_subscribed);
	STEAM_CALLBACK_MANUAL(SteamWorkshop, _on_item_unsubscribed, RemoteStoragePublishedFileUnsubscribed_t,
						  callback_item_unsubscribed);

	CCallResult<SteamWorkshop, CreateItemResult_t> call_result_create_item;
	CCallResult<SteamWorkshop, SubmitItemUpdateResult_t> call_result_submit_item_update;

	void _on_create_item_completed(CreateItemResult_t* result, bool io_failure);
	void _on_submit_item_update_completed(SubmitItemUpdateResult_t* result, bool io_failure);

	static inline void _log_error(const String& message) { UtilityFunctions::printerr("SteamWorkshop: ", message); }

  public:
	SteamWorkshop() = default;
	~SteamWorkshop() override { shutdown(); }

	bool initialize(int64_t target_app_id = 4070440);
	void shutdown();

	bool is_initialized() const { return initialized; }
	bool is_steam_running() const;
	void run_callbacks();

	PackedInt64Array get_subscribed_items() const;
	Dictionary get_item_info(int64_t published_file_id) const;
	bool download_item(int64_t published_file_id, bool high_priority = true);
	void subscribe_item(int64_t published_file_id);
	void unsubscribe_item(int64_t published_file_id);

	bool open_workshop_overlay(const String& workshop_url = "");

	void create_workshop_item();
	bool upload_workshop_item(int64_t published_file_id, const String& title, const String& description,
							  const String& content_folder, const String& preview_image_path,
							  const PackedStringArray& tags, const String& change_note, int visibility = 0);
	Dictionary get_update_progress() const;

  protected:
	static void _bind_methods();
};
#endif // GOZEN_STEAM_ENABLED
