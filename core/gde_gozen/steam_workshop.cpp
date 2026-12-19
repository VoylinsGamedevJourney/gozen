#ifdef GOZEN_STEAM_ENABLED
#include "steam_workshop.hpp"

#include <algorithm>
#include <vector>


bool SteamWorkshop::initialize(int64_t target_app_id) {
	if (initialized) {
		return true;
	}

	if (!SteamAPI_Init()) {
		_log_error("SteamAPI_Init() failed. Steam client may not be running.");
		return false;
	}

	app_id = SteamUtils() ? SteamUtils()->GetAppID() : static_cast<uint32>(target_app_id);
	if (app_id == 0) {
		app_id = static_cast<uint32>(target_app_id);
	}
	callback_item_installed.Register(this, &SteamWorkshop::_on_item_installed);
	callback_download_item_result.Register(this, &SteamWorkshop::_on_download_item_result);
	callback_item_subscribed.Register(this, &SteamWorkshop::_on_item_subscribed);
	callback_item_unsubscribed.Register(this, &SteamWorkshop::_on_item_unsubscribed);
	initialized = true;
	return true;
}


void SteamWorkshop::shutdown() {
	if (!initialized) {
		return;
	}
	call_result_create_item.Cancel();
	call_result_submit_item_update.Cancel();
	callback_item_installed.Unregister();
	callback_download_item_result.Unregister();
	callback_item_subscribed.Unregister();
	callback_item_unsubscribed.Unregister();
	current_update_handle = k_UGCUpdateHandleInvalid;
	current_update_file_id = k_PublishedFileIdInvalid;
	initialized = false;
	SteamAPI_Shutdown();
}


bool SteamWorkshop::is_steam_running() const { return initialized && SteamAPI_IsSteamRunning(); }


void SteamWorkshop::run_callbacks() {
	if (initialized) {
		SteamAPI_RunCallbacks();
	}
}


PackedInt64Array SteamWorkshop::get_subscribed_items() const {
	PackedInt64Array subscribed_ids;
	if (!initialized || !SteamUGC()) {
		return subscribed_ids;
	}

	uint32 item_count = SteamUGC()->GetNumSubscribedItems();
	if (item_count == 0) {
		return subscribed_ids;
	}

	std::vector<PublishedFileId_t> raw_ids(item_count);
	uint32 fetched_count = SteamUGC()->GetSubscribedItems(raw_ids.data(), item_count);
	subscribed_ids.resize(static_cast<int64_t>(fetched_count));
	for (uint32 index = 0; index < fetched_count; ++index) {
		subscribed_ids.set(static_cast<int64_t>(index), static_cast<int64_t>(raw_ids[index]));
	}
	return subscribed_ids;
}


Dictionary SteamWorkshop::get_item_info(int64_t published_file_id) const {
	Dictionary info;
	info["id"] = published_file_id;
	info["subscribed"] = false;
	info["installed"] = false;
	info["needs_update"] = false;
	info["downloading"] = false;
	info["download_pending"] = false;
	info["folder"] = String();
	info["size_on_disk"] = static_cast<int64_t>(0);
	info["timestamp"] = static_cast<int64_t>(0);
	if (!initialized || !SteamUGC()) {
		return info;
	}

	const PublishedFileId_t item_id = static_cast<PublishedFileId_t>(published_file_id);
	const uint32 item_state = SteamUGC()->GetItemState(item_id);
	const bool is_subscribed = (item_state & k_EItemStateSubscribed) != 0;
	const bool is_installed = (item_state & k_EItemStateInstalled) != 0;
	const bool needs_update = (item_state & k_EItemStateNeedsUpdate) != 0;
	const bool is_downloading = (item_state & k_EItemStateDownloading) != 0;
	const bool is_download_pending = (item_state & k_EItemStateDownloadPending) != 0;

	info["subscribed"] = is_subscribed;
	info["installed"] = is_installed;
	info["needs_update"] = needs_update;
	info["downloading"] = is_downloading;
	info["download_pending"] = is_download_pending;

	if (is_installed) {
		uint64 size_on_disk = 0;
		char folder_buffer[4096] = {};
		uint32 update_timestamp = 0;
		if (SteamUGC()->GetItemInstallInfo(item_id, &size_on_disk, folder_buffer, sizeof(folder_buffer),
										   &update_timestamp)) {
			info["folder"] = String::utf8(folder_buffer);
			info["size_on_disk"] = static_cast<int64_t>(size_on_disk);
			info["timestamp"] = static_cast<int64_t>(update_timestamp);
		}
	}
	return info;
}


bool SteamWorkshop::download_item(int64_t published_file_id, bool high_priority) {
	if (!initialized || !SteamUGC()) {
		return false;
	}
	return SteamUGC()->DownloadItem(static_cast<PublishedFileId_t>(published_file_id), high_priority);
}


void SteamWorkshop::subscribe_item(int64_t published_file_id) {
	if (!initialized || !SteamUGC()) {
		return;
	}
	SteamUGC()->SubscribeItem(static_cast<PublishedFileId_t>(published_file_id));
}


void SteamWorkshop::unsubscribe_item(int64_t published_file_id) {
	if (!initialized || !SteamUGC()) {
		return;
	}
	SteamUGC()->UnsubscribeItem(static_cast<PublishedFileId_t>(published_file_id));
}


bool SteamWorkshop::open_workshop_overlay(const String& workshop_url) {
	if (!initialized || !SteamFriends() || !SteamUtils() || !SteamUtils()->IsOverlayEnabled()) {
		return false;
	}
	String target_url = workshop_url;
	if (target_url.is_empty()) {
		target_url = String("https://steamcommunity.com/app/") + String::num_uint64(app_id) + String("/workshop/");
	}
	CharString utf8_url = target_url.utf8();
	SteamFriends()->ActivateGameOverlayToWebPage(utf8_url.get_data());
	return true;
}


void SteamWorkshop::create_workshop_item() {
	if (!initialized || !SteamUGC()) {
		emit_signal("item_created", static_cast<int64_t>(0), false, static_cast<int>(k_EResultFail));
		return;
	}
	SteamAPICall_t api_call = SteamUGC()->CreateItem(app_id, k_EWorkshopFileTypeCommunity);
	call_result_create_item.Set(api_call, this, &SteamWorkshop::_on_create_item_completed);
}


bool SteamWorkshop::upload_workshop_item(int64_t published_file_id, const String& title, const String& description,
										 const String& content_folder, const String& preview_image_path,
										 const PackedStringArray& tags, const String& change_note, int visibility) {
	if (!initialized || !SteamUGC()) {
		return false;
	}
	const PublishedFileId_t item_id = static_cast<PublishedFileId_t>(published_file_id);
	UGCUpdateHandle_t update_handle = SteamUGC()->StartItemUpdate(app_id, item_id);
	if (update_handle == k_UGCUpdateHandleInvalid) {
		return false;
	}
	CharString utf8_title = title.utf8();
	CharString utf8_description = description.utf8();
	CharString utf8_content_folder = content_folder.utf8();
	CharString utf8_preview_path = preview_image_path.utf8();
	CharString utf8_change_note = change_note.utf8();

	if (!title.is_empty()) {
		SteamUGC()->SetItemTitle(update_handle, utf8_title.get_data());
	}
	if (!description.is_empty()) {
		SteamUGC()->SetItemDescription(update_handle, utf8_description.get_data());
	}
	if (!content_folder.is_empty()) {
		SteamUGC()->SetItemContent(update_handle, utf8_content_folder.get_data());
	}
	if (!preview_image_path.is_empty()) {
		SteamUGC()->SetItemPreview(update_handle, utf8_preview_path.get_data());
	}

	const int clamped_visibility =
		std::clamp(visibility, static_cast<int>(k_ERemoteStoragePublishedFileVisibilityPublic),
				   static_cast<int>(k_ERemoteStoragePublishedFileVisibilityUnlisted));
	SteamUGC()->SetItemVisibility(update_handle,
								  static_cast<ERemoteStoragePublishedFileVisibility>(clamped_visibility));
	if (!tags.is_empty()) {
		std::vector<CharString> utf8_tags;
		std::vector<const char*> tag_pointers;
		utf8_tags.reserve(tags.size());
		tag_pointers.reserve(tags.size());
		for (int64_t tag_index = 0; tag_index < tags.size(); ++tag_index) {
			utf8_tags.push_back(tags[tag_index].utf8());
			tag_pointers.push_back(utf8_tags.back().get_data());
		}
		SteamParamStringArray_t tag_array;
		tag_array.m_ppStrings = tag_pointers.data();
		tag_array.m_nNumStrings = static_cast<int32>(tag_pointers.size());
		SteamUGC()->SetItemTags(update_handle, &tag_array);
	}
	current_update_handle = update_handle;
	current_update_file_id = item_id;
	SteamAPICall_t api_call = SteamUGC()->SubmitItemUpdate(update_handle, utf8_change_note.get_data());
	call_result_submit_item_update.Set(api_call, this, &SteamWorkshop::_on_submit_item_update_completed);
	return true;
}


Dictionary SteamWorkshop::get_update_progress() const {
	Dictionary progress;
	progress["status"] = static_cast<int>(k_EItemUpdateStatusInvalid);
	progress["bytes_processed"] = static_cast<int64_t>(0);
	progress["bytes_total"] = static_cast<int64_t>(0);
	if (!initialized || !SteamUGC() || current_update_handle == k_UGCUpdateHandleInvalid) {
		return progress;
	}

	uint64 bytes_processed = 0;
	uint64 bytes_total = 0;
	EItemUpdateStatus status = SteamUGC()->GetItemUpdateProgress(current_update_handle, &bytes_processed, &bytes_total);
	progress["status"] = static_cast<int>(status);
	progress["bytes_processed"] = static_cast<int64_t>(bytes_processed);
	progress["bytes_total"] = static_cast<int64_t>(bytes_total);
	return progress;
}


void SteamWorkshop::_on_item_installed(ItemInstalled_t* param) {
	if (param && param->m_unAppID == app_id) {
		emit_signal("item_installed", static_cast<int64_t>(param->m_nPublishedFileId));
	}
}


void SteamWorkshop::_on_download_item_result(DownloadItemResult_t* param) {
	if (param && param->m_unAppID == app_id) {
		emit_signal("item_downloaded", static_cast<int64_t>(param->m_nPublishedFileId),
					static_cast<int>(param->m_eResult));
	}
}


void SteamWorkshop::_on_item_subscribed(RemoteStoragePublishedFileSubscribed_t* param) {
	if (param && param->m_nAppID == app_id) {
		emit_signal("item_subscribed", static_cast<int64_t>(param->m_nPublishedFileId));
	}
}


void SteamWorkshop::_on_item_unsubscribed(RemoteStoragePublishedFileUnsubscribed_t* param) {
	if (param && param->m_nAppID == app_id) {
		emit_signal("item_unsubscribed", static_cast<int64_t>(param->m_nPublishedFileId));
	}
}


void SteamWorkshop::_on_create_item_completed(CreateItemResult_t* result, bool io_failure) {
	if (io_failure || !result) {
		emit_signal("item_created", static_cast<int64_t>(0), false, static_cast<int>(k_EResultFail));
		return;
	}
	emit_signal("item_created", static_cast<int64_t>(result->m_nPublishedFileId),
				result->m_bUserNeedsToAcceptWorkshopLegalAgreement, static_cast<int>(result->m_eResult));
}


void SteamWorkshop::_on_submit_item_update_completed(SubmitItemUpdateResult_t* result, bool io_failure) {
	const PublishedFileId_t fallback_id = current_update_file_id;
	current_update_handle = k_UGCUpdateHandleInvalid;
	current_update_file_id = k_PublishedFileIdInvalid;

	if (io_failure || !result) {
		emit_signal("item_updated", static_cast<int64_t>(fallback_id), false, static_cast<int>(k_EResultFail));
		return;
	}
	emit_signal("item_updated", static_cast<int64_t>(result->m_nPublishedFileId),
				result->m_bUserNeedsToAcceptWorkshopLegalAgreement, static_cast<int>(result->m_eResult));
}


void SteamWorkshop::_bind_methods() {
	ADD_SIGNAL(MethodInfo("item_installed", PropertyInfo(Variant::INT, "published_file_id")));
	ADD_SIGNAL(MethodInfo("item_downloaded", PropertyInfo(Variant::INT, "published_file_id"),
						  PropertyInfo(Variant::INT, "result_code")));
	ADD_SIGNAL(MethodInfo("item_subscribed", PropertyInfo(Variant::INT, "published_file_id")));
	ADD_SIGNAL(MethodInfo("item_unsubscribed", PropertyInfo(Variant::INT, "published_file_id")));
	ADD_SIGNAL(MethodInfo("item_created", PropertyInfo(Variant::INT, "published_file_id"),
						  PropertyInfo(Variant::BOOL, "needs_legal_agreement"),
						  PropertyInfo(Variant::INT, "result_code")));
	ADD_SIGNAL(MethodInfo("item_updated", PropertyInfo(Variant::INT, "published_file_id"),
						  PropertyInfo(Variant::BOOL, "needs_legal_agreement"),
						  PropertyInfo(Variant::INT, "result_code")));

	ClassDB::bind_method(D_METHOD("initialize", "target_app_id"), &SteamWorkshop::initialize, DEFVAL(4070440));
	ClassDB::bind_method(D_METHOD("shutdown"), &SteamWorkshop::shutdown);
	ClassDB::bind_method(D_METHOD("is_initialized"), &SteamWorkshop::is_initialized);
	ClassDB::bind_method(D_METHOD("is_steam_running"), &SteamWorkshop::is_steam_running);
	ClassDB::bind_method(D_METHOD("run_callbacks"), &SteamWorkshop::run_callbacks);

	ClassDB::bind_method(D_METHOD("get_subscribed_items"), &SteamWorkshop::get_subscribed_items);
	ClassDB::bind_method(D_METHOD("get_item_info", "published_file_id"), &SteamWorkshop::get_item_info);
	ClassDB::bind_method(D_METHOD("download_item", "published_file_id", "high_priority"), &SteamWorkshop::download_item,
						 DEFVAL(true));
	ClassDB::bind_method(D_METHOD("subscribe_item", "published_file_id"), &SteamWorkshop::subscribe_item);
	ClassDB::bind_method(D_METHOD("unsubscribe_item", "published_file_id"), &SteamWorkshop::unsubscribe_item);

	ClassDB::bind_method(D_METHOD("open_workshop_overlay", "workshop_url"), &SteamWorkshop::open_workshop_overlay,
						 DEFVAL(""));

	ClassDB::bind_method(D_METHOD("create_workshop_item"), &SteamWorkshop::create_workshop_item);
	ClassDB::bind_method(D_METHOD("upload_workshop_item", "published_file_id", "title", "description", "content_folder",
								  "preview_image_path", "tags", "change_note", "visibility"),
						 &SteamWorkshop::upload_workshop_item, DEFVAL(0));
	ClassDB::bind_method(D_METHOD("get_update_progress"), &SteamWorkshop::get_update_progress);
}
#endif // GOZEN_STEAM_ENABLED
