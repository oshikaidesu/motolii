#ifndef MOTOLII_SHELF_SHELF_FOLDERS_H_
#define MOTOLII_SHELF_SHELF_FOLDERS_H_

// Resolves bundled and user shelf directories and tracks file-watcher generations.

#include <atomic>
#include <filesystem>
#include <vector>

namespace motolii {

std::atomic<int>& files_changed();
std::filesystem::path doc_engine(const char* part);
// Returns shelf folders in ascending priority (bundled, legacy user, current user).
std::vector<std::filesystem::path> doc_folders(const char* folder);
std::vector<std::filesystem::path> doc_folder_files(const char* folder,
                                                    const char* extension);
bool doc_folder_moved(int& seen);
std::string resolve_shelf_path(const std::string& raw);

}  // namespace motolii

#endif  // MOTOLII_SHELF_SHELF_FOLDERS_H_
